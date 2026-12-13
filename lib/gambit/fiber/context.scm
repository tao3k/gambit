;;;============================================================================

;;; File: "context.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Scheduler State, Per-Carrier Worker Context, Lock-Free Carrier TLS & Freelist

;;;----------------------------------------------------------------------------
;;; Inline Thread-Local Carrier Context & Lazy #f Control-State Access

(define (%get-tc)
  (macro-thread-control-state (##current-thread)))

(define (%set-tc! val)
  (macro-if-c-compiled
   (##c-code
    "___SCMOBJ ___thr = ___CURRENTTHREAD;
     ___SCMOBJ ___old = ___THREAD_CONTROL_STATE_FIELD(___thr);
     ___SCMOBJ ___val = ___ARG1;
     if (___old != ___val) {
       if (___old != ___FAL) ___TC_SUSPEND_DIRTY(___ps, ___old);
       ___GC_WRITE_BARRIER(___ps, ___thr, &___THREAD_CONTROL_STATE_FIELD(___thr), ___val);
       ___WORD_STORE_RELAXED(&___THREAD_CONTROL_STATE_FIELD(___thr), ___val);
       if (___val != ___FAL) ___TC_MOUNT_BARRIER(___ps, ___val);
     }
     ___RESULT = ___VOID;"
    val)
   (macro-thread-control-state-set! (##current-thread) val)))

;; Clear the carrier thread's control-state on completed/aborted fiber exit and
;; recycle a clean, wiped `%tc-state` into the carrier's single-slot cache.
;; Never invoked on fiber yield (which transfers `tc` into `%fk-tc`).
(define (%release-tc! ctx)
  (let ((tc (%get-tc)))
    (if tc
        (begin
          (%set-tc! #f)
          (if (and (not (%wctx-tc-cache ctx))
                   (fx= (%tc-win-sp-fast tc) 0)
                   (fx= (%tc-mark-sp-fast tc) 0)
                   (null? (%tc-mc-tail-fast tc))
                   (null? (%tc-barriers-fast tc)))
              (begin
                (%tc-marks-set-fast! tc '())
                (%tc-handlers-set-fast! tc '())
                (%tc-rewind-escape-set-fast! tc #f)
                (%tc-rewind-frame-set-fast! tc #f)
                (%tc-eh-outer-denv-set-fast! tc #f)
                (%tc-eh-outer-proc-set-fast! tc #f)
                (%tc-eh-tramp-denv-set-fast! tc #f)
                (%tc-eh-tramp-proc-set-fast! tc #f)
                (%tc-pctx-eh-set-fast! tc #f)
                (%tc-pctx-dw-set-fast! tc #f)
                (%wctx-tc-cache-set! ctx tc)))))))

;; Dynamically remove `guard-frame` from the current thread's metacontinuation
;; stack (O(1) pointer compare on top frame; preserves all outer frames).
(define (%mc-pop-guard! guard-frame)
  (let ((tc (%get-tc)))
    (if tc
        (let ((mc (%tc-mc-fast tc)))
          (if (pair? mc)
              (if (eq? (car mc) guard-frame)
                  (%tc-mc-set-fast! tc (cdr mc))
                  (let loop ((cur mc) (acc '()))
                    (cond
                      ((null? cur) #!void)
                      ((eq? (car cur) guard-frame)
                       (%tc-mc-set-fast! tc (append (reverse acc) (cdr cur))))
                      (else
                       (loop (cdr cur) (cons (car cur) acc)))))))))))

;;;----------------------------------------------------------------------------
;;; Scheduler, Worker Context & Per-Carrier Recycled %fiber-k Freelist

(define %MAX-LIFO-STREAK 8)
(define %MAX-FK-POOL 64)
(define %MAX-NURSERY-BATCH 32)

;; Unexported private sentinels (cannot collide with any user value)
(define %CH-EMPTY (cons 'ch-empty '()))
(define %CH-RETRY (cons 'ch-retry '()))
(define %CH-WAKE-TX (cons 'ch-wake-tx '()))
(define %CH-WAKE-RX (cons 'ch-wake-rx '()))

(define-type %fiber-k
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000006
  constructor: %make-fiber-k
  predicate: %fiber-k?
  (raw-k %fk-raw-k %fk-raw-k-set!)  ;; native Gambit continuation (cleared on recycle)
  (tc    %fk-tc    %fk-tc-set!)     ;; saved per-fiber thread control-state
  (val   %fk-val   %fk-val-set!)    ;; intrusive resume/send payload
  (next  %fk-next  %fk-next-set!)   ;; intrusive wait-queue / freelist link
  (sched %fk-sched)                 ;; immutable owning %scheduler (for safe cross-thread wake)
  (owner %fk-owner %fk-owner-set!)) ;; capturing carrier wid (fixnum) for stack-affinity resume

(define-type %scheduler
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000001
  constructor: %make-scheduler
  predicate: %scheduler?
  (num-workers    %sched-num-workers)
  (deques         %sched-deques)         ;; vector of W %local-dq
  (global-q       %sched-global-q)       ;; lf-queue for external wakeups & overflow
  (global-pending %sched-global-pending) ;; 128B-padded pending count (>= global-q len)
  (spawned-vec    %sched-spawned-vec)    ;; vector of W 128B-padded monotonic counters
  (completed-vec  %sched-completed-vec)  ;; vector of W 128B-padded monotonic counters
  (root-done      %sched-root-done)      ;; fxatom (0 -> 1)
  (root-box       %sched-root-box)       ;; box holding (ok? . val-or-exc)
  (searching      %sched-searching)      ;; 128B-padded count of active steal-searchers
  (max-searching  %sched-max-searching)  ;; cap = max(1, W/2) preventing steal herds
  (parker         %sched-parker)         ;; off-heap OS futex/ulock parker handle
  (pcores         %sched-pcores)         ;; performance-core count for heterogeneous tiers
  (timer-lock     %sched-timer-lock)     ;; fxatom spinlock for lazy timer-wheel init
  (timer          %sched-timer %sched-timer-set!) ;; lazy %timer-wheel or #f
  (blocking-lock  %sched-blocking-lock)  ;; fxatom spinlock for lazy blocking pool init
  (blocking       %sched-blocking %sched-blocking-set!) ;; lazy %blocking-pool or #f
  (io-lock        %sched-io-lock)        ;; fxatom spinlock for lazy async I/O reactor init
  (io             %sched-io %sched-io-set!) ;; lazy %io-reactor or #f
  (ext-spawned    %sched-ext-spawned)    ;; fxatom root/external spawn counter (keeps spawned-vec owner-only)
  (persistent?    %sched-persistent?)    ;; #t for make-fiber-runtime, #f for one-shot run-fibers
  (shutdown       %sched-shutdown)       ;; fxatom (0=OPEN, 1=SHUTDOWN) for persistent runtime
  (rt-admit       %sched-rt-admit)       ;; fxatom: bit 0=CLOSED, bits 1..=in-flight external submissions
  (epoch-parker   %sched-epoch-parker)   ;; dedicated OS parker waking join!/block-on/shutdown waiters
  (draining       %sched-draining)       ;; fxatom (0=NORMAL, 1=DRAINING_TASKS during shutdown)
  (drain-done     %sched-drain-done)     ;; fxatom (0=PENDING, 1=ALL_TASKS_DRAINED)
  (ep-ref         %sched-ep-ref)         ;; fxatom: bit 0=EP_DESTROYED, bits 1..=active join! ep users
  (caller-slot    %sched-caller-slot)    ;; fxatom: 0=FREE, 1=BORROWED (carrier 0 for persistent w>=2)
  (caller-done    %sched-caller-done)    ;; fxatom: 0=RUNNING, 1=OK, 2=ERR for borrowed block-on
  (caller-wctx    %sched-caller-wctx %sched-caller-wctx-set!) ;; pre-allocated wid=0 %worker-ctx or #f
  (deep-idle      %sched-deep-idle)     ;; native green-thread #(mtx cv sleepers) for deep-idle park or #f
  (inboxes        %sched-inboxes))      ;; vector of W 8-slot lock-free affinity inboxes

(define-type %worker-ctx
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000002
  constructor: %make-worker-ctx
  predicate: %worker-ctx?
  (sched        %wctx-sched)
  (wid          %wctx-wid)
  (dq           %wctx-dq)
  (spawned      %wctx-spawned)          ;; owner-only 128B-padded monotonic spawned
  (completed    %wctx-completed)        ;; owner-only 128B-padded monotonic completed
  (lifo         %wctx-lifo         %wctx-lifo-set!)         ;; private 1-slot LIFO (0 atomics!)
  (lifo-streak  %wctx-lifo-streak  %wctx-lifo-streak-set!)  ;; anti-starvation counter
  (ticks        %wctx-ticks        %wctx-ticks-set!)        ;; fairness poll counter
  (sched-k      %wctx-sched-k      %wctx-sched-k-set!)      ;; reusable trampoline continuation
  (fk-pool       %wctx-fk-pool       %wctx-fk-pool-set!)       ;; private %fiber-k freelist
  (fk-pool-len   %wctx-fk-pool-len   %wctx-fk-pool-len-set!)
  (steal-cursor  %wctx-steal-cursor  %wctx-steal-cursor-set!)  ;; sticky productive victim wid
  (nursery-cur   %wctx-nursery-cur   %wctx-nursery-cur-set!)   ;; target nursery for unified credit
  (nursery-batch %wctx-nursery-batch %wctx-nursery-batch-set!) ;; unified non-negative credit (0..32)
  (lifo-n        %wctx-lifo-n        %wctx-lifo-n-set!)        ;; nursery associated with lifo slot
  (picked-n      %wctx-picked-n      %wctx-picked-n-set!)      ;; nursery of last popped/stolen task
  (carrier-tls   %wctx-carrier-tls   %wctx-carrier-tls-set!)   ;; lock-free per-carrier user/actor TLS
  (tc-cache      %wctx-tc-cache      %wctx-tc-cache-set!)      ;; single-slot recycled clean %tc-state
  (sleep-pool    %wctx-sleep-pool    %wctx-sleep-pool-set!)    ;; nursery-resident intrusive sleep-node pool
  (sleep-pool-len %wctx-sleep-pool-len %wctx-sleep-pool-len-set!))

(define (%outside-run-fibers-error!)
  (error "fiber operation called outside run-fibers"))

(define (fiber-carrier-wid)
  (let ((ctx (macro-thread-specific (##current-thread))))
    (if (%worker-ctx? ctx)
        (%wctx-wid ctx)
        #f)))

(define (fiber-carrier-tls)
  (let ((ctx (macro-thread-specific (##current-thread))))
    (if (%worker-ctx? ctx)
        (%wctx-carrier-tls ctx)
        #f)))

(define (fiber-carrier-tls-set! val)
  (let ((ctx (macro-thread-specific (##current-thread))))
    (if (%worker-ctx? ctx)
        (%wctx-carrier-tls-set! ctx val)
        (%outside-run-fibers-error!))))

(define (%current-wctx)
  (let ((ctx (macro-thread-specific (##current-thread))))
    (if (%worker-ctx? ctx)
        ctx
        (%outside-run-fibers-error!))))

;; Unchecked carrier-thread worker-ctx load for internal scheduler callbacks
;; that are guaranteed to run exclusively on initialized carrier threads.
(define (%carrier-wctx)
  (macro-thread-specific (##current-thread)))

(define (%parker-wake-one! sched)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if parker
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           ___VOLATILE ___WORD *___sp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG2, ___tVECTOR));
           fiber_parker_wake_one_ptr(___p, ___sp);
           ___RESULT = ___VOID;"
          parker (%sched-searching sched))))
   #!void))

(define (%parker-wake-elastic! sched rem multi?)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if (and parker (fx> rem 0))
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           ___VOLATILE ___WORD *___sp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG2, ___tVECTOR));
           ___WORD ___r = ___INT(___ARG5);
           if (fiber_parker_io_armed(___p)) {
             fiber_io_wake_sleeper_elastic(___p, ___sp, (int)___INT(___ARG3), (int)___INT(___ARG4), ___r);
           } else if (___ARG6 != ___FAL && ___r >= 2) {
             fiber_parker_wake_n_ptr(___p, (___r > 8) ? 8 : (int)___r);
           } else {
             fiber_parker_wake_one_ptr(___p, ___sp);
           }
           ___RESULT = ___VOID;"
          parker (%sched-searching sched) (%sched-pcores sched) (%sched-num-workers sched) rem multi?)))
   (if (and multi? (fx>= rem 2))
       (%parker-wake-n! sched (if (fx> rem 8) 8 rem))
       (%parker-wake-one! sched))))

(define (%io-steal-skip? sched wid num-workers vlen)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (and parker (fx> vlen 0)
          (##c-code
           "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
            ___RESULT = fiber_io_steal_skip(___p, (int)___INT(___ARG2), (int)___INT(___ARG3), (int)___INT(___ARG4), (int)___INT(___ARG5)) ? ___TRU : ___FAL;"
           parker wid (%sched-pcores sched) num-workers vlen)))
   #f))

(define (%parker-wake-sleeper-only! sched)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if parker
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           fiber_parker_wake_sleeper_only(___p);
           ___RESULT = ___VOID;"
          parker)))
   #!void))

(define (%parker-wake-sleepers-n! sched n)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if (and parker (fx> n 0))
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           fiber_parker_wake_sleepers_n(___p, ___INT(___ARG2));
           ___RESULT = ___VOID;"
          parker n)))
   #!void))

(define (%parker-wake-sleepers-io! sched surplus uncovered)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if (and parker (or (fx> surplus 0) (fx> uncovered 0)))
         (let* ((nw (%sched-num-workers sched))
                (pc (%sched-pcores sched))
                (eff-pc (if (fx< nw pc) nw pc)))
           (##c-code
            "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
             int ___sur = ___INT(___ARG2), ___unc = ___INT(___ARG3), ___ep = ___INT(___ARG4);
             if (___unc == 0 && ___ep > 0) fiber_parker_wake_p_only_n_ptr(___p, ___sur);
             else fiber_parker_wake_sleepers_io(___p, ___sur, ___unc);
             ___RESULT = ___VOID;"
            parker surplus uncovered eff-pc))))
   #!void))

(define (%parker-wake-n! sched n)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if (and parker (fx> n 0))
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           fiber_parker_wake_n_ptr(___p, ___INT(___ARG2));
           ___RESULT = ___VOID;"
          parker n)))
   #!void))

(define (%parker-wake-all! parker)
  (macro-if-c-compiled
   (if parker
       (##c-code
        "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         fiber_parker_wake_all_ptr(___p);
         ___RESULT = ___VOID;"
        parker))
   #!void))

(define (%parker-evict-for-blocking! sched)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if parker
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           fiber_parker_evict_waiters_ptr(___p);
           ___RESULT = ___VOID;"
          parker)))
   #!void))

(define (%parker-any-inbox? parker nw)
  (macro-if-c-compiled
   (if parker
       (##c-code
        "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         ___RESULT = fiber_inbox_any_nonempty(___p, (int)___INT(___ARG2)) ? ___TRU : ___FAL;"
        parker nw)
       #f)
   #f))

(define (%parker-own-inbox? parker wid)
  (macro-if-c-compiled
   (if parker
       (##c-code
        "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         int ___w = (int)___INT(___ARG2);
         ___RESULT = (___p && ___w >= 0 && ___w < FIBER_MAX_DIRECT_WORKERS &&
                      __atomic_load_n(&___p->workers[___w].inbox_count, __ATOMIC_SEQ_CST) > 0)
                     ? ___TRU : ___FAL;"
        parker wid)
       #f)
   #f))

(define (%parker-own-inbox-rlx? parker wid)
  (macro-if-c-compiled
   (if parker
       (##c-code
        "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         int ___w = (int)___INT(___ARG2);
         ___RESULT = (___p && ___w >= 0 && ___w < FIBER_MAX_DIRECT_WORKERS &&
                      __atomic_load_n(&___p->workers[___w].inbox_count, __ATOMIC_RELAXED) > 0)
                     ? ___TRU : ___FAL;"
        parker wid)
       #f)
   #f))

(define (%sched-inbox-pop-local! ctx sched)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if parker
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           ___RESULT = fiber_inbox_try_pop(___ps, ___ARG2, ___p, (int)___INT(___ARG3));"
          parker (%sched-inboxes sched) (%wctx-wid ctx))
         #f))
   #f))

(define (%sched-steal-peer-inbox! ctx sched)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if parker
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           int ___wid = (int)___INT(___ARG3), ___nw = (int)___INT(___ARG4), ___pc = (int)___INT(___ARG5);
           int ___lim = (___nw < FIBER_MAX_DIRECT_WORKERS) ? ___nw : FIBER_MAX_DIRECT_WORKERS;
           int ___eff_pc = (___nw < ___pc) ? ___nw : ___pc;
           int ___io_live = fiber_parker_io_armed(___p);
           uint64_t ___pmask = (___eff_pc >= 64) ? ~0ULL : ((1ULL << (unsigned int)___eff_pc) - 1ULL);
           ___SCMOBJ ___res = ___FAL;
           for (int ___k = 0; ___k < ___lim; ___k++) {
             int ___v = (___wid + ___k) % ___lim;
             int ___ic = __atomic_load_n(&___p->workers[___v].inbox_count, __ATOMIC_RELAXED);
             if (___ic <= 0) continue;
             if (___wid >= ___eff_pc && ___v < ___eff_pc) {
               if (___io_live) {
                 uint64_t ___pm = (uint64_t)(uint32_t)__atomic_load_n(&___p->p_bits, __ATOMIC_ACQUIRE);
                 if ((___pm & ___pmask) != 0ULL) { (void)fiber_bits_wake_one(&___p->p_bits, ___p->workers); continue; }
                 uint64_t ___dr = __atomic_load_n(&___p->io_driver_bits, __ATOMIC_ACQUIRE);
                 if (___eff_pc - __builtin_popcountll((___pm | ___dr) & ___pmask) > 0) continue;
               } else if (___ic < 2) continue;
             }
             ___res = fiber_inbox_try_pop(___ps, ___ARG2, ___p, ___v);
             if (___res != ___FAL) break;
           }
           ___RESULT = ___res;"
          parker (%sched-inboxes sched) (%wctx-wid ctx) (%sched-num-workers sched) (%sched-pcores sched))
         #f))
   #f))

;; Zero-allocation per-carrier nursery-resident %fiber-k pop/recycle
;; (0 atomics, 0 mature->young write barriers, 0 GC retention).
(define (%alloc-fk! ctx raw-k tc val)
  (let ((fk
         (macro-if-c-compiled
          (##c-code
           "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
            ___SCMOBJ ___fk = ___ctx_f[10];
            if (___fk == ___FAL) {
              ___RESULT = ___FAL;
            } else {
              ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
              if (!fiber_fk_pool_flush_if_mature(___ps, ___ARG1, ___ctx_f, ___fk_f)) {
                ___SCMOBJ ___nxt = ___fk_f[4];
                ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___nxt);
                ___WORD_STORE_RELAXED(&___ctx_f[10], ___nxt);
                ___ctx_f[11] = ___FIX(___INT(___ctx_f[11]) - 1);
                ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[1], ___ARG2);
                ___WORD_STORE_RELAXED(&___fk_f[1], ___ARG2);
                ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[2], ___ARG3);
                ___WORD_STORE_RELAXED(&___fk_f[2], ___ARG3);
                ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[3], ___ARG4);
                ___WORD_STORE_RELAXED(&___fk_f[3], ___ARG4);
                if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                  ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___FAL);
                }
                ___WORD_STORE_RELAXED(&___fk_f[4], ___FAL);
                ___fk_f[6] = ___ctx_f[2];
                ___RESULT = ___fk;
              } else {
                ___RESULT = ___FAL;
              }
            }"
           ctx raw-k tc val)
          (let ((f (%wctx-fk-pool ctx)))
            (if f
                (begin
                  (%wctx-fk-pool-set! ctx (%fk-next f))
                  (%wctx-fk-pool-len-set! ctx (fx- (%wctx-fk-pool-len ctx) 1))
                  (%fk-raw-k-set! f raw-k)
                  (%fk-tc-set! f tc)
                  (%fk-val-set! f val)
                  (%fk-next-set! f #f)
                  (%fk-owner-set! f (%wctx-wid ctx))
                  f)
                #f)))))
    (if fk fk (%make-fiber-k raw-k tc val #f (%wctx-sched ctx) (%wctx-wid ctx)))))

;; Single-C-block inline nursery-only %fiber-k recycle: always clears GC-retained
;; fields (preventing stale mature->young pointers to reclaimed oneshot stacks)
;; and only retains nursery-resident objects in ctx.fk-pool.
(define (%free-fk! ctx fk)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___fk_f  = ___BODY_AS(___ARG2, ___tSTRUCTURE);
     int ___satb = (___ps->mem.satb_active_ != 0);
     if (___EXPECT_FALSE(___satb)) {
       ___GC_WRITE_BARRIER(___ps, ___ARG2, &___fk_f[1], ___FAL);
       ___GC_WRITE_BARRIER(___ps, ___ARG2, &___fk_f[2], ___FAL);
       ___GC_WRITE_BARRIER(___ps, ___ARG2, &___fk_f[3], ___FAL);
     }
     ___WORD_STORE_RELAXED(&___fk_f[1], ___FAL);
     ___WORD_STORE_RELAXED(&___fk_f[2], ___FAL);
     ___WORD_STORE_RELAXED(&___fk_f[3], ___FAL);
     ___WORD ___len = ___INT(___ctx_f[11]);
     if (___len < 64 && FIBER_FK_PTR_IN_NURSERY(___ps, ___fk_f)) {
       ___SCMOBJ ___head = ___ctx_f[10];
       if (___head != ___FAL) {
         ___WORD *___hf = ___BODY_AS(___head, ___tSTRUCTURE);
         if (!FIBER_FK_PTR_IN_NURSERY(___ps, ___hf)) {
           ___head = ___FAL;
           ___len = 0;
         }
       }
       if (___EXPECT_FALSE(___satb)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG2, &___fk_f[4], ___head);
       }
       ___WORD_STORE_RELAXED(&___fk_f[4], ___head);
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___ARG2);
       ___WORD_STORE_RELAXED(&___ctx_f[10], ___ARG2);
       ___ctx_f[11] = ___FIX(___len + 1);
     } else {
       if (___EXPECT_FALSE(___satb)) {
         ___GC_WRITE_BARRIER(___ps, ___ARG2, &___fk_f[4], ___FAL);
       }
       ___WORD_STORE_RELAXED(&___fk_f[4], ___FAL);
     }
     ___RESULT = ___VOID;"
    ctx fk)
   (begin
     (%fk-raw-k-set! fk #f)
     (%fk-tc-set! fk #f)
     (%fk-val-set! fk #f)
     (let ((len (%wctx-fk-pool-len ctx)))
       (if (fx< len %MAX-FK-POOL)
           (begin
             (%fk-next-set! fk (%wctx-fk-pool ctx))
             (%wctx-fk-pool-set! ctx fk)
             (%wctx-fk-pool-len-set! ctx (fx+ len 1)))
           (%fk-next-set! fk #f))))))

;; Zero-allocation nursery-resident intrusive sleep-node pop/recycle.
(define (%alloc-sleep-node! ctx dl-us tw)
  (let ((nd
         (macro-if-c-compiled
          (##c-code
           "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
            ___SCMOBJ ___nd = ___ctx_f[19];
            if (___nd == ___FAL) {
              ___RESULT = ___FAL;
            } else {
              ___WORD *___nf = ___BODY_AS(___nd, ___tVECTOR);
              if (FIBER_FK_PTR_IN_NURSERY(___ps, ___nf)) {
                ___SCMOBJ ___nxt = ___nf[5];
                ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[19], ___nxt);
                ___WORD_STORE_RELAXED(&___ctx_f[19], ___nxt);
                ___ctx_f[20] = ___FIX(___INT(___ctx_f[20]) - 1);
                ___nf[0] = ___ARG2;
                ___nf[2] = ___FIX(0);
                if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                  ___GC_WRITE_BARRIER(___ps, ___nd, &___nf[3], ___FAL);
                  ___GC_WRITE_BARRIER(___ps, ___nd, &___nf[5], ___FAL);
                }
                ___WORD_STORE_RELAXED(&___nf[3], ___FAL);
                ___GC_WRITE_BARRIER(___ps, ___nd, &___nf[4], ___ARG3);
                ___WORD_STORE_RELAXED(&___nf[4], ___ARG3);
                ___WORD_STORE_RELAXED(&___nf[5], ___FAL);
                ___RESULT = ___nd;
              } else {
                if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                  ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[19], ___FAL);
                }
                ___WORD_STORE_RELAXED(&___ctx_f[19], ___FAL);
                ___ctx_f[20] = ___FIX(0);
                ___RESULT = ___FAL;
              }
            }"
           ctx dl-us tw)
          (let ((h (%wctx-sleep-pool ctx)))
            (if h
                (begin
                  (%wctx-sleep-pool-set! ctx (##vector-ref h 5))
                  (%wctx-sleep-pool-len-set! ctx (fx- (%wctx-sleep-pool-len ctx) 1))
                  (##vector-set! h 0 dl-us)
                  (##vector-set! h 2 0)
                  (##vector-set! h 3 #f)
                  (##vector-set! h 4 tw)
                  (##vector-set! h 5 #f)
                  h)
                #f)))))
    (if nd nd (vector dl-us 'sleep 0 #f tw #f))))

(define (%free-sleep-node! ctx nd)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___nf = ___BODY_AS(___ARG2, ___tVECTOR);
     int ___satb = (___ps->mem.satb_active_ != 0);
     if (___EXPECT_FALSE(___satb)) {
       ___GC_WRITE_BARRIER(___ps, ___ARG2, &___nf[3], ___FAL);
       ___GC_WRITE_BARRIER(___ps, ___ARG2, &___nf[4], ___FAL);
     }
     ___WORD_STORE_RELAXED(&___nf[3], ___FAL);
     ___WORD_STORE_RELAXED(&___nf[4], ___FAL);
     ___WORD ___len = ___INT(___ctx_f[20]);
     if (___len < 64 && FIBER_FK_PTR_IN_NURSERY(___ps, ___nf)) {
       ___SCMOBJ ___head = ___ctx_f[19];
       if (___head != ___FAL && !FIBER_FK_PTR_IN_NURSERY(___ps, ___BODY_AS(___head, ___tVECTOR))) {
         ___head = ___FAL;
         ___len = 0;
       }
       if (___EXPECT_FALSE(___satb)) ___GC_WRITE_BARRIER(___ps, ___ARG2, &___nf[5], ___head);
       ___WORD_STORE_RELAXED(&___nf[5], ___head);
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[19], ___ARG2);
       ___WORD_STORE_RELAXED(&___ctx_f[19], ___ARG2);
       ___ctx_f[20] = ___FIX(___len + 1);
     } else {
       if (___EXPECT_FALSE(___satb)) ___GC_WRITE_BARRIER(___ps, ___ARG2, &___nf[5], ___FAL);
       ___WORD_STORE_RELAXED(&___nf[5], ___FAL);
     }
     ___RESULT = ___VOID;"
    ctx nd)
   (begin
     (##vector-set! nd 3 #f)
     (##vector-set! nd 4 #f)
     (let ((len (%wctx-sleep-pool-len ctx)))
       (if (fx< len %MAX-FK-POOL)
           (begin
             (##vector-set! nd 5 (%wctx-sleep-pool ctx))
             (%wctx-sleep-pool-set! ctx nd)
             (%wctx-sleep-pool-len-set! ctx (fx+ len 1)))
           (##vector-set! nd 5 #f))))))

;; Global queue enqueue/dequeue maintaining global-pending >= global-q length.
(define (%sched-enqueue-global! sched task)
  (%fxatom-add-acqrel! (%sched-global-pending sched) 1)
  (lf-queue-enqueue! (%sched-global-q sched) task)
  (%parker-wake-one! sched)
  (let ((bp (%sched-blocking sched)))
    (if (and bp (fx> (%fxatom-load-rlx (%bp-car-waiters bp)) 0))
        (%bp-wake-one-carrier! bp))))

(define (%sched-try-dequeue-global! sched)
  (let ((gp (%sched-global-pending sched)))
    (if (fx= (%fxatom-load-acq gp) 0)
        #f
        (let ((t (lf-queue-try-dequeue-or! (%sched-global-q sched) #f)))
          (if t
              (begin
                (%fxatom-sub-acqrel! gp 1)
                t)
              #f)))))

;; Push (task, nursery) pair to inline local deque (packing pair ONLY on 4096-overflow to global-q).
(define (%sched-push-dq-pair! ctx task n)
  (let ((sched (%wctx-sched ctx)))
    (if (%dq-push-pair! (%wctx-dq ctx) task n)
        (%parker-wake-one! sched)
        (%sched-enqueue-global! sched (if n (cons task n) task)))))

;; Quiet variant for batched I/O dispatch: caller issues ONE trailing %parker-wake-n!.
(define (%sched-push-dq-pair-quiet! ctx task n)
  (if (not (%dq-push-pair! (%wctx-dq ctx) task n))
      (%sched-enqueue-global! (%wctx-sched ctx) (if n (cons task n) task))))

(define (%sched-push-dq! ctx task)
  (%sched-push-dq-pair! ctx task #f))

;; Push to private LIFO slot, evicting any prior (task, nursery) occupant to local deque.
(define (%sched-push-lifo! ctx task)
  (let ((prev (%wctx-lifo ctx))
        (prev-n (%wctx-lifo-n ctx)))
    (%wctx-lifo-set! ctx task)
    (%wctx-lifo-n-set! ctx #f)
    (if prev
        (%sched-push-dq-pair! ctx prev prev-n))))

(define (%sched-push-lifo-quiet! ctx task)
  (let ((prev (%wctx-lifo ctx))
        (prev-n (%wctx-lifo-n ctx)))
    (%wctx-lifo-set! ctx task)
    (%wctx-lifo-n-set! ctx #f)
    (if prev
        (%sched-push-dq-pair-quiet! ctx prev prev-n))))

;; Wake task onto current carrier's LIFO slot if inside this scheduler, else global-q.
(define (%sched-wake! sched task)
  (let ((ctx (macro-thread-specific (##current-thread))))
    (if (and (%worker-ctx? ctx) (eq? (%wctx-sched ctx) sched))
        (%sched-push-lifo! ctx task)
        (%sched-enqueue-global! sched task))))

;; Wake a parked `%fiber-k` onto its owning scheduler safely from ANY caller
;; (same scheduler carrier -> fast LIFO; external OS thread or foreign
;; scheduler -> owning scheduler's lock-free global queue + OS parker wake).
(define (%wake-fk! fk)
  (let ((ctx (macro-thread-specific (##current-thread)))
        (target-sched (%fk-sched fk)))
    (if (and (%worker-ctx? ctx) (eq? (%wctx-sched ctx) target-sched))
        (%sched-push-lifo! ctx fk)
        (%sched-enqueue-global! target-sched fk))))

;; Owner-affinity wake for a parked `%fiber-k` (used by cross-worker timer expiry):
;; routes directly to the continuation's owning P-core inbox only when its inbox
;; is empty (0 queueing delay) and either the owner is parked in p_bits or no
;; I/O shard is sleeping in kevent (preventing spurious EVFILT_USER wakes while
;; preserving Dekker SEQ_CST zero-lost-wakeup guarantees).
(define (%wake-fk-affinity! fk)
  (let ((ctx (macro-thread-specific (##current-thread)))
        (target-sched (%fk-sched fk)))
    (if (and (%worker-ctx? ctx) (eq? (%wctx-sched ctx) target-sched))
        (if (macro-if-c-compiled
             (##c-code
              "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
               ___WORD *___fk_f  = ___BODY_AS(___ARG2, ___tSTRUCTURE);
               ___SCMOBJ ___ok   = ___FAL;
               int ___own = ___FIXNUMP(___fk_f[6]) ? (int)___INT(___fk_f[6]) : -1;
               if (___own >= 0 && ___own < FIBER_MAX_DIRECT_WORKERS) {
                 ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
                 int ___nw  = (int)___INT(___sch_f[1]);
                 int ___pc  = (int)___INT(___sch_f[12]);
                 int ___wid = (int)___INT(___ctx_f[2]);
                 ___SCMOBJ ___pk_obj = ___sch_f[11];
                 fiber_os_parker_t *___pp = (___pk_obj != ___FAL)
                   ? (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pk_obj, ___tU64VECTOR)))[0]
                   : NULL;
                 if (___pp != NULL && ___own < ___pc && ___own < ___nw && ___own != ___wid &&
                     __atomic_load_n(&___pp->workers[___own].inbox_count, __ATOMIC_RELAXED) == 0) {
                   uint64_t ___obit = (1ULL << (unsigned int)___own);
                   int ___own_in_io = ((__atomic_load_n(&___pp->io_driver_bits, __ATOMIC_RELAXED) & ___obit) != 0ULL);
                   if (!___own_in_io && fiber_inbox_try_push(___ps, ___sch_f[31], ___pp, ___own, ___ARG2)) {
                     if (!fiber_parker_wake_worker(___pp, ___own) &&
                         (__atomic_load_n(&___pp->io_driver_bits, __ATOMIC_SEQ_CST) & ___obit) != 0ULL) {
                       fiber_parker_wake_io_drivers_for_mask(___pp, ___obit);
                     }
                     ___ok = ___TRU;
                   }
                 }
               }
               ___RESULT = ___ok;"
              ctx fk)
             #f)
            #!void
            (%sched-push-lifo! ctx fk))
        (%sched-enqueue-global! target-sched fk))))

;; Batched quiet wake from carrier I/O harvest: pushes locally without per-event
;; parker wakes and returns 1 if queued locally (0 if routed externally).
(define (%wake-fk-quiet! ctx fk)
  (let ((target-sched (%fk-sched fk)))
    (if (eq? (%wctx-sched ctx) target-sched)
        (begin
          (%sched-push-lifo-quiet! ctx fk)
          1)
        (begin
          (%sched-enqueue-global! target-sched fk)
          0))))

;; Sharded quiescence check:
;; Fast-skip while root fiber has not yet finished (root-done == 0 guarantees completed < spawned).
;; Once root-done == 1, scan ALL completed[0..W-1] (acq), seq_cst fence, then ALL spawned[0..W-1] (acq).
(define (%sched-quiescent? sched)
  (if (fx= (%fxatom-load-acq (%sched-root-done sched)) 0)
      #f
      (let ((w (%sched-num-workers sched))
            (cvec (%sched-completed-vec sched))
            (svec (%sched-spawned-vec sched)))
        (let cloop ((i 0) (c 0))
          (if (fx< i w)
              (cloop (fx+ i 1)
                     (fx+ c (%fxatom-load-acq (##vector-ref cvec i))))
              (begin
                (%seq-cst-fence!)
                (let sloop ((j 0) (s (%fxatom-load-acq (%sched-ext-spawned sched))))
                  (if (fx< j w)
                      (sloop (fx+ j 1)
                             (fx+ s (%fxatom-load-acq (##vector-ref svec j))))
                      (fx= c s)))))))))

;; Bounded searching-worker permit (caps concurrent steal scanners to max(1, W/2)).
(define (%sched-try-acquire-search! sched)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___sp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[9], ___tVECTOR));
     ___WORD ___cap = ___INT(___f[10]);
     ___SCMOBJ ___ok = ___FAL;
     int ___i;
     for (___i = 0; ___i < 4; ___i++) {
       ___WORD ___cur = ___INT(___atomic_word_load(___sp, 1));
       if (___cur >= ___cap) break;
       if (___atomic_word_cas(___sp, ___FIX(___cur), ___FIX(___cur + 1), 3) == ___FIX(___cur)) {
         ___ok = ___TRU;
         break;
       }
     }
     ___RESULT = ___ok;"
    sched)
   (let ((box (%sched-searching sched))
         (cap (%sched-max-searching sched)))
     (let ((cur (%fxatom-load-acq box)))
       (and (fx< cur cap)
            (fx= (%fxatom-cas-acq! box cur (fx+ cur 1)) cur))))))

(define (%sched-release-search! sched)
  (%fxatom-sub-seq! (%sched-searching sched) 1))

;; Pure-C epoch-guarded global timer minimum deadline & unified tick-gate
;; predicate shared by yield, channel, I/O, sleep, and nursery fast paths.
(macro-if-c-compiled
 (c-declare "
#define FIBER_TIMER_DL_MASK  0x0000FFFFFFFFFFFFULL
#define FIBER_TIMER_SCAN_BIT (1ULL << 48)

static inline int fiber_timer_tighten_global_min(fiber_os_parker_t *p, uint64_t dl_us) {
  if (!p || dl_us == 0ULL) return 0;
  if (dl_us > FIBER_TIMER_DL_MASK) dl_us = FIBER_TIMER_DL_MASK;
  uint64_t cur = __atomic_load_n(&p->timer_state, __ATOMIC_SEQ_CST);
  for (;;) {
    uint64_t cur_dl = cur & FIBER_TIMER_DL_MASK;
    int scanning = (cur & FIBER_TIMER_SCAN_BIT) != 0ULL;
    if (cur_dl != 0ULL && dl_us >= cur_dl && !scanning) return 0;
    uint64_t cur_ep = cur >> 49;
    uint64_t next_ep = (cur_ep + 1ULL) & 0x7FFFULL;
    int tighten = (cur_dl == 0ULL || dl_us < cur_dl);
    uint64_t next_dl = tighten ? dl_us : cur_dl;
    uint64_t desired = (next_ep << 49) | (cur & FIBER_TIMER_SCAN_BIT) | next_dl;
    if (__atomic_compare_exchange_n(&p->timer_state, &cur, desired, 0,
                                    __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
      return tighten;
    }
  }
}

static inline int fiber_timer_republish_cas(fiber_os_parker_t *p,
                                            uint64_t old_state,
                                            uint64_t new_min) {
  if (!p) return 1;
  if (new_min > FIBER_TIMER_DL_MASK) new_min = FIBER_TIMER_DL_MASK;
  uint64_t expected = old_state;
  uint64_t next_ep = ((old_state >> 49) + 1ULL) & 0x7FFFULL;
  uint64_t desired = (next_ep << 49) | new_min;
  if (__atomic_compare_exchange_n(&p->timer_state, &expected, desired, 0,
                                  __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
    if (new_min != 0ULL) {
      uint64_t now = (uint64_t)fiber_monotonic_us();
      if (new_min <= now || (new_min - now) < 2000ULL) {
        fiber_parker_wake_sleeper_only(p);
      }
    }
    return 1;
  }
  return 0;
}

static inline int fiber_tick_needs_sched(___WORD *ctx_f, ___WORD *sch_f,
                                         ___WORD ticks, int check_batch,
                                         uint64_t io_empty_throttle_us) {
  if ((ticks & 15) == 15) {
    if (check_batch && ___INT(ctx_f[14]) > 0) return 1;
    if (___INT(ctx_f[2]) == 0 && sch_f[20] != ___FAL &&
        ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(sch_f[28], ___tVECTOR)), 0)) != 0) {
      return 1;
    }
    fiber_os_parker_t *pp = (sch_f[11] != ___FAL)
      ? (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(sch_f[11], ___tU64VECTOR)))[0]
      : NULL;
    if (sch_f[14] != ___FAL) {
      if (!pp) return 1;
      uint64_t mdl = __atomic_load_n(&pp->timer_state, __ATOMIC_RELAXED) & FIBER_TIMER_DL_MASK;
      if (mdl != 0ULL && mdl <= fiber_monotonic_us()) return 1;
    }
    if ((ticks & 31) == 31 && sch_f[18] != ___FAL) {
      if (!pp) return 1;
      int ns = __atomic_load_n(&pp->io_num_shards, __ATOMIC_ACQUIRE);
      for (int si = 0; si < ns; si++) {
        int32_t *wp = pp->io_waiters_arr[si];
        uint32_t *dp = pp->io_driver_locked_arr[si];
        uint32_t *np = pp->io_nowait_arr[si];
        uint64_t *ep = pp->io_last_empty_arr[si];
        if (wp && dp && np &&
            __atomic_load_n(wp, __ATOMIC_RELAXED) > 0 &&
            __atomic_load_n(dp, __ATOMIC_RELAXED) == 0u &&
            __atomic_load_n(np, __ATOMIC_RELAXED) == 0u) {
          if (io_empty_throttle_us == 0ULL) return 1;
          uint64_t last_e = ep ? __atomic_load_n(ep, __ATOMIC_RELAXED) : 0ULL;
          if (last_e == 0ULL) return 1;
          uint64_t now_u = fiber_monotonic_us();
          if (now_u >= last_e && (now_u - last_e) >= io_empty_throttle_us) return 1;
        }
      }
    }
  }
  if ((ticks & 31) == 31) {
    ___VOLATILE ___WORD *gp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(sch_f[4], ___tVECTOR));
    if (___INT(___atomic_word_load(gp, 0)) > 0) return 1;
  }
  return 0;
}
")
 #!void)

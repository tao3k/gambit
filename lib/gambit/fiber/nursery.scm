;;;============================================================================

;;; File: "nursery.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Structured Concurrency Nursery & Batched Completion Credit

;;;----------------------------------------------------------------------------
;;; Structured Concurrency Nursery
;;; (Zero-Capture Children via ##with-exception-handler + Unwind-Safe Abort)

(define-type nursery
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000003
  constructor: %make-nursery
  predicate: nursery?
  (sched       %nursery-sched)
  (active      %nursery-active)      ;; 128B-padded fxatom (isolated from lock/waiter-k)
  (lock        %nursery-lock)        ;; fxatom spinlock
  (waiter-k    %nursery-waiter-k     %nursery-waiter-k-set!)
  (first-err   %nursery-first-err    %nursery-first-err-set!)
  (has-err?    %nursery-has-err?     %nursery-has-err?-set!)
  (err-handler %nursery-err-handler  %nursery-err-handler-set!)
  (cancelled   %nursery-cancelled)   ;; 128B-padded fxatom (0=live, 1=cancelled, 2=closed)
  (cancel-ch   %nursery-cancel-ch    %nursery-cancel-ch-set!)) ;; lazy broadcast cancel channel or #f

(define (%nursery-cancel-ch-seq n)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___RESULT = ___gc_atomic_slot_load(&___f[9], 4);"
    n)
   (%nursery-cancel-ch n)))

(define (%nursery-cancel-ch-set-seq! n ch)
  (macro-if-c-compiled
   (begin
     (##c-code
      "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
       ___gc_atomic_slot_store_release(___ps, ___ARG1, &___f[9], ___ARG2,
                                       ___EXT(___gc_write_barrier_slow),
                                       ___EXT(___gc_satb_barrier_val));
       ___RESULT = ___VOID;"
      n ch)
     (%seq-cst-fence!))
   (%nursery-cancel-ch-set! n ch)))

(define (%nursery-close-cancel-ch! n)
  (let ((lock (%nursery-lock n))
        (ch #f))
    (%spin-lock! lock)
    (set! ch (%nursery-cancel-ch n))
    (%spin-unlock! lock)
    (if ch (fiber-channel-close! ch))))

;; Lock-free Dekker close for monotonic write-once `cancel-ch`: caller MUST have
;; already published `cancelled != 0` with seq_cst ordering before calling this.
(define (%nursery-close-cancel-ch-fast! n)
  (macro-if-c-compiled
   (let ((ch (%nursery-cancel-ch-seq n)))
     (if ch (fiber-channel-close! ch)))
   (%nursery-close-cancel-ch! n)))

(define (nursery-cancel! n)
  (if (not (nursery? n))
      (error "nursery-cancel!: expected nursery" n))
  (%fxatom-cas-seq! (%nursery-cancelled n) 0 1)
  (%nursery-close-cancel-ch-fast! n)
  #!void)

(define (nursery-cancelled? n)
  (if (not (nursery? n))
      (error "nursery-cancelled?: expected nursery" n))
  (not (fx= (%fxatom-load-acq (%nursery-cancelled n)) 0)))

;; Lazily allocate a broadcast unbuffered cancellation channel for nursery `n`.
;; Guaranteed to be closed whenever `nursery-cancelled?` is #t regardless of
;; whether `nursery-cancel!` ran before or after this call.
(define (nursery-cancel-channel n)
  (if (not (nursery? n))
      (error "nursery-cancel-channel: expected nursery" n))
  (let ((lock (%nursery-lock n))
        (ch #f)
        (already-cancelled? #f))
    (%spin-lock! lock)
    (set! ch (%nursery-cancel-ch n))
    (if (not ch)
        (begin
          (set! ch (make-fiber-channel 0))
          (%nursery-cancel-ch-set-seq! n ch)))
    (set! already-cancelled? (not (fx= (%fxatom-load-seq (%nursery-cancelled n)) 0)))
    (%spin-unlock! lock)
    (if (or already-cancelled? (not (fx= (%fxatom-load-seq (%nursery-cancelled n)) 0)))
        (fiber-channel-close! ch))
    ch))

(define (%nursery-record-error! n exc)
  ;; Automatically signal cooperative cancellation to sibling fibers on first error.
  (%fxatom-cas-seq! (%nursery-cancelled n) 0 1)
  (let ((ch #f))
    (%spin-lock! (%nursery-lock n))
    (if (not (%nursery-has-err? n))
        (begin
          (%nursery-has-err?-set! n #t)
          (%nursery-first-err-set! n exc)))
    (set! ch (%nursery-cancel-ch n))
    (%spin-unlock! (%nursery-lock n))
    (if ch (fiber-channel-close! ch))))

(define (%nursery-sub-active! n cnt)
  (let ((prev (%fxatom-sub-acqrel! (%nursery-active n) cnt)))
    (if (fx= prev cnt)
        (let ((lock (%nursery-lock n))
              (wk #f))
          (%spin-lock! lock)
          (set! wk (%nursery-waiter-k n))
          (%nursery-waiter-k-set! n #f)
          (%spin-unlock! lock)
          (if wk
              (begin
                (%fk-val-set! wk #!void)
                (%sched-wake! (%nursery-sched n) wk)))))))

(define (%nursery-flush! ctx)
  (let ((cnt (%wctx-nursery-batch ctx)))
    (if (fx> cnt 0)
        (let ((n (%wctx-nursery-cur ctx)))
          (%wctx-nursery-batch-set! ctx 0)
          (%wctx-nursery-cur-set! ctx #f)
          (%nursery-sub-active! n cnt))))
  (if (not (%dq-empty-rlx? (%wctx-dq ctx)))
      (%parker-wake-one! (%wctx-sched ctx))))

(define (%nursery-child-done-batched! ctx n)
  (let ((cur (%wctx-nursery-cur ctx)))
    (if (eq? cur n)
        (let ((cnt (fx+ (%wctx-nursery-batch ctx) 1)))
          (if (fx>= cnt %MAX-NURSERY-BATCH)
              (begin
                (%wctx-nursery-batch-set! ctx 0)
                (%wctx-nursery-cur-set! ctx #f)
                (%nursery-sub-active! n cnt))
              (%wctx-nursery-batch-set! ctx cnt)))
        (begin
          (if cur (%nursery-flush! ctx))
          (%wctx-nursery-cur-set! ctx n)
          (%wctx-nursery-batch-set! ctx 1)))))

;; Executed on the clean carrier trampoline AFTER ##continuation-graft has
;; completed all dynamic-wind after thunks of the aborting child fiber.
(define (%nursery-child-abort! n exc)
  (let ((cur-ctx (%current-wctx)))
    (%nursery-flush! cur-ctx)
    (%nursery-record-error! n exc)
    (%nursery-sub-active! n 1)
    (%release-tc! cur-ctx)
    (%fxatom-inc-owner-rel! (%wctx-completed cur-ctx))
    (%worker-dispatch cur-ctx 0)))

;; Zero-closure multi-arg continuation receiver for nursery join park.
;; Grafts onto the clean carrier trampoline before publishing `raw-k` so a
;; concurrent child completion cannot reclaim `raw-k`'s stack span while this
;; carrier is still executing below its break frame.
(define (%park-nursery-on-sched! ctx raw-k n)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #!void))
         (lock (%nursery-lock n))
         (wake-now? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (if (fx= (%fxatom-load-acq (%nursery-active n)) 0)
        (set! wake-now? #t)
        (%nursery-waiter-k-set! n fk))
    (%spin-unlock! lock)
    (if wake-now?
        (%sched-push-lifo! ctx fk))
    (%sched-switch-next! ctx)))

(define (%park-nursery-cont! raw-k n)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %park-nursery-on-sched! ctx raw-k n)))

;; Idempotent nursery teardown: flushes batched credits on the current carrier,
;; drops the parent's initial credit, parks until every spawned child finishes,
;; and seals `cancelled` = 2 (closed). Guarded by `joined-box` so repeated
;; exits under multi-shot composable replay can never drive `active` negative.
(define (%nursery-teardown! n joined-box)
  (if (not (car joined-box))
      (begin
        (set-car! joined-box #t)
        (let ((cur-ctx (%carrier-wctx)))
          (if (eq? (%wctx-nursery-cur cur-ctx) n)
              (let* ((drop (fx+ (%wctx-nursery-batch cur-ctx) 1)))
                (%wctx-nursery-batch-set! cur-ctx 0)
                (%wctx-nursery-cur-set! cur-ctx #f)
                (let ((prev (%fxatom-sub-acqrel! (%nursery-active n) drop)))
                  (if (fx> prev drop)
                      (##continuation-capture %park-nursery-cont! n))))
              (begin
                (%nursery-flush! cur-ctx)
                (let ((prev (%fxatom-sub-acqrel! (%nursery-active n) 1)))
                  (if (fx> prev 1)
                      (##continuation-capture %park-nursery-cont! n))))))
        (%fxatom-set-seq! (%nursery-cancelled n) 2)
        (%nursery-close-cancel-ch-fast! n))))

(define (%make-nursery-child-eh n)
  (lambda (e)
    (let ((cur-ctx (%current-wctx)))
      (##continuation-graft (%wctx-sched-k cur-ctx)
                            %nursery-child-abort! n e))))

(define %nursery-child-eh-code
  (let ((eh (let () (declare (inlining-limit 0)) (%make-nursery-child-eh #f))))
    (let ((code (and (##closure? eh) (##closure-code eh))))
      (%mc-register-escaping-eh-code! code)
      code)))

;; Cold escaping exception handler for `with-nursery`: preserves strict LIFO
;; inner dynamic-wind unwinding before cancelling & joining child fibers.
(define (%nursery-cleanup-eh-invoke! cur-eh entry-dw n joined-box guard-frame exc)
  (let ((cur-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))))
    (if (and (not (eq? cur-dw entry-dw))
             (fx> (macro-dynwind-level cur-dw) (macro-dynwind-level entry-dw)))
        (%mc-unwind-dw-to!
         cur-dw
         entry-dw
         (lambda ()
           (let ((eh-tc (%get-tc)))
             (if eh-tc (%tc-rewind-escape-set-fast! eh-tc #f)))
           (if guard-frame (%mc-pop-guard-fast! guard-frame))
           (%fxatom-cas-seq! (%nursery-cancelled n) 0 1)
           (%nursery-close-cancel-ch-fast! n)
           (%nursery-teardown! n joined-box)
           (macro-dynamic-bind exception-handler cur-eh (lambda () (cur-eh exc)))))
        (begin
          (let ((eh-tc (%get-tc)))
            (if eh-tc (%tc-rewind-escape-set-fast! eh-tc #f)))
          (if guard-frame (%mc-pop-guard-fast! guard-frame))
          (%fxatom-cas-seq! (%nursery-cancelled n) 0 1)
          (%nursery-close-cancel-ch-fast! n)
          (%nursery-teardown! n joined-box)
          (macro-dynamic-bind exception-handler cur-eh (lambda () (cur-eh exc)))))))

(define (%make-nursery-cleanup-eh cur-eh entry-dw n joined-box guard-frame)
  (lambda (exc)
    (%nursery-cleanup-eh-invoke! cur-eh entry-dw n joined-box guard-frame exc)))

(define %nursery-cleanup-eh-code
  (let ((eh (let () (declare (inlining-limit 0)) (%make-nursery-cleanup-eh #f #f #f #f #f))))
    (let ((code (and (##closure? eh) (##closure-code eh))))
      (%mc-register-escaping-eh-code! code)
      code)))

(define (with-nursery proc)
  (if (not (procedure? proc))
      (error "with-nursery: expected procedure" proc))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (n (%make-nursery sched
                           (%make-padded-fxatom 1)
                           (%make-fxatom 0)
                           #f
                           #f
                           #f
                           #f
                           (%make-fxatom 0)
                           #f))
         (child-eh (let () (declare (inlining-limit 0)) (%make-nursery-child-eh n)))
         (joined-box (cons #f #f))
         (tc (%get-tc))
         (cur-denv (macro-thread-denv (##current-thread)))
         (cur-eh (##cdr (macro-denv-exception-handler cur-denv))))
    (%nursery-err-handler-set! n child-eh)
    (cond
      ((and tc
            (%fiber-eh-trampoline-fast? tc cur-eh)
            (%fiber-escaping-eh-fast? (%fiber-eh-trampoline-prev-fast cur-eh)))
       (let ((gf (%make-unwind-guard-frame-fast
                  tc
                  (lambda (phase)
                    (if (eq? phase 'unwind)
                        (begin
                          (%fxatom-cas-seq! (%nursery-cancelled n) 0 1)
                          (%nursery-close-cancel-ch-fast! n)
                          (%nursery-teardown! n joined-box)))))))
         (%tc-mc-set-fast! tc (cons gf (%tc-mc-fast tc)))
         (let ((res (proc n)))
           (%mc-pop-guard-fast! gf)
           (%nursery-teardown! n joined-box)
           (if (%nursery-has-err? n)
               (raise (%nursery-first-err n))
               res))))
      ((%fiber-escaping-eh-fast? cur-eh)
       (let* ((gf (if tc
                      (let ((g (%make-unwind-guard-frame-fast
                                tc
                                (lambda (phase)
                                  (if (eq? phase 'unwind)
                                      (begin
                                        (%fxatom-cas-seq! (%nursery-cancelled n) 0 1)
                                        (%nursery-close-cancel-ch-fast! n)
                                        (%nursery-teardown! n joined-box)))))))
                        (%tc-mc-set-fast! tc (cons g (%tc-mc-fast tc)))
                        g)
                      #f))
              (entry-dw (macro-denv-dynwind cur-denv))
              (eh (let ()
                    (declare (inlining-limit 0))
                    (%make-nursery-cleanup-eh cur-eh entry-dw n joined-box gf)))
              (res (##dynamic-env-bind
                    (macro-denv-set cur-denv exception-handler eh)
                    (lambda () (proc n)))))
         (if gf (%mc-pop-guard-fast! gf))
         (%nursery-teardown! n joined-box)
         (if (%nursery-has-err? n)
             (raise (%nursery-first-err n))
             res)))
      (else
       (let* ((in-eh? #f)
              (suspended? #f)
              (guard-frame
               (if tc
                   (let ((gf (%make-unwind-guard-frame-fast
                              tc
                              (lambda (phase)
                                (cond
                                  ((eq? phase 'unwind)
                                   (if (not in-eh?)
                                       (begin
                                         (%fxatom-cas-seq! (%nursery-cancelled n) 0 1)
                                         (%nursery-close-cancel-ch-fast! n)
                                         (%nursery-teardown! n joined-box))))
                                  ((eq? phase 'suspend)
                                   (set! suspended? #t))
                                  ((eq? phase 'restore)
                                   (set! suspended? #f)))))))
                     (%tc-mc-set-fast! tc (cons gf (%tc-mc-fast tc)))
                     gf)
                   #f))
              (res (macro-dynamic-bind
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
                                       (%nursery-record-error! n exc)
                                       (%nursery-teardown! n joined-box)))))))))
                    (lambda () (proc n)))))
         (if guard-frame (%mc-pop-guard-fast! guard-frame))
         (%nursery-teardown! n joined-box)
         (if (%nursery-has-err? n)
             (raise (%nursery-first-err n))
             res))))))

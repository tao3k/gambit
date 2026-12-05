;;;============================================================================

;;; File: "cancel.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; 3-State Waiter/Child-Bit Hierarchical Cancellation Token (fiber-cancel-token)

;;;----------------------------------------------------------------------------
;;; Hierarchical Cooperative Cancellation Token Tree (fiber-cancel-token)
;;;
;;; Parent cancellation cascades iteratively to every descendant token, waking
;;; any direct single-waiter `waiter-fk` (zero channel allocation) and closing
;;; any lazily materialized broadcast `done-ch`. Child cancellation is strictly
;;; isolated and never affects the parent or siblings.

;; 3-state waiter/child-bit encoding for `(%fctok-cancelled tok)`:
;;   0 = OPEN          (no children, waiters, done-ch, or sel-rx -> lock-free cancel)
;;   1 = OPEN_WATCHED  (has child/waiter/done-ch/sel-rx -> locked cancel cascade)
;;   2 = CANCELLED     (terminal)
(define-type fiber-cancel-token
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000015
  constructor: %make-fiber-cancel-token
  predicate: fiber-cancel-token?
  (cancelled %fctok-cancelled)
  (lock      %fctok-lock)
  (children  %fctok-children  %fctok-children-set!)
  (waiter-fk %fctok-waiter-fk %fctok-waiter-fk-set!)
  (done-ch   %fctok-done-ch   %fctok-done-ch-set!)
  (sel-rx    %fctok-sel-rx    %fctok-sel-rx-set!))

(define (make-fiber-cancel-token)
  (%make-fiber-cancel-token (%make-fxatom 0) (%make-fxatom 0) '() #f #f '()))

;; Lock-free cancel fast path:
;;   1  = transitioned OPEN(0) -> CANCELLED(2), zero waiters/children
;;   0  = already CANCELLED(2)
;;  -1  = OPEN_WATCHED(1) -> caller must run locked cascade
(define (%fctok-cancel-fast-c! tok)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___WORD ___cur = ___atomic_word_load(___p, 1);
     ___WORD ___out = -1;
     if (___cur == ___FIX(2)) {
       ___out = 0;
     } else if (___cur == ___FIX(0)) {
       if (___atomic_word_cas(___p, ___FIX(0), ___FIX(2), 3) == ___FIX(0)) {
         ___out = 1;
       } else {
         ___out = (___atomic_word_load(___p, 1) == ___FIX(2)) ? 0 : -1;
       }
     }
     ___RESULT = ___FIX(___out);"
    tok)
   (let* ((canc (%fctok-cancelled tok))
          (s (%fxatom-load-acq canc)))
     (cond
       ((fx= s 2) 0)
       ((fx= s 0)
        (if (fx= (%fxatom-cas-seq! canc 0 2) 0)
            1
            (if (fx= (%fxatom-load-acq canc) 2) 0 -1)))
       (else -1)))))

;; Must be called under `(%fctok-lock tok)`.
;; Marks state OPEN(0) -> OPEN_WATCHED(1) via seq_cst CAS; returns #t if
;; token is still open (observer attached safely) or #f if already CANCELLED(2).
(define (%fctok-mark-watched! tok)
  (let* ((canc (%fctok-cancelled tok))
         (s (%fxatom-load-seq canc)))
    (cond
      ((fx= s 0)
       (if (fx= (%fxatom-cas-seq! canc 0 1) 0)
           #t
           (fx= (%fxatom-load-seq canc) 1)))
      ((fx= s 1) #t)
      (else #f))))

(define (fiber-cancel-token-cancelled? tok)
  (if (not (fiber-cancel-token? tok))
      (error "fiber-cancel-token-cancelled?: expected fiber-cancel-token" tok))
  (fx= (%fxatom-load-acq (%fctok-cancelled tok)) 2))

(define (fiber-cancel-token-child parent)
  (if (not (fiber-cancel-token? parent))
      (error "fiber-cancel-token-child: expected fiber-cancel-token" parent))
  (let ((child (%make-fiber-cancel-token (%make-fxatom 0) (%make-fxatom 0) '() #f #f '()))
        (lock (%fctok-lock parent))
        (already? #f))
    (%spin-lock! lock)
    (if (%fctok-mark-watched! parent)
        (%fctok-children-set! parent (cons child (%fctok-children parent)))
        (set! already? #t))
    (%spin-unlock! lock)
    (if already?
        (%fxatom-set-seq! (%fctok-cancelled child) 2))
    child))

(define (fiber-cancel-token-channel tok)
  (if (not (fiber-cancel-token? tok))
      (error "fiber-cancel-token-channel: expected fiber-cancel-token" tok))
  (let ((lock (%fctok-lock tok))
        (ch #f))
    (%spin-lock! lock)
    (set! ch (%fctok-done-ch tok))
    (%spin-unlock! lock)
    (if ch
        ch
        (let ((fresh (make-fiber-channel 0))
              (canc? #f))
          (if (fx= (%fxatom-load-acq (%fctok-cancelled tok)) 2)
              (fiber-channel-close! fresh))
          (%spin-lock! lock)
          (let ((cur (%fctok-done-ch tok)))
            (if cur
                (set! ch cur)
                (begin
                  (set! ch fresh)
                  (%fctok-done-ch-set! tok fresh))))
          (set! canc? (not (%fctok-mark-watched! tok)))
          (%spin-unlock! lock)
          (if canc?
              (fiber-channel-close! ch))
          ch))))

(define (fiber-cancel-token-cancel! tok)
  (if (not (fiber-cancel-token? tok))
      (error "fiber-cancel-token-cancel!: expected fiber-cancel-token" tok))
  ;; Wait-free fast path on unwatched OPEN(0) -> CANCELLED(2) or idempotent re-cancel
  (if (fx< (%fctok-cancel-fast-c! tok) 0)
      (let loop ((stack (list tok)))
        (if (pair? stack)
            (let* ((cur (car stack))
                   (rest (cdr stack)))
              (if (and (not (eq? cur tok))
                       (fx>= (%fctok-cancel-fast-c! cur) 0))
                  (loop rest)
                  (let ((lock (%fctok-lock cur))
                        (kids '())
                        (wfk #f)
                        (ch #f)
                        (sels '()))
                    (%spin-lock! lock)
                    (if (not (fx= (%fxatom-load-seq (%fctok-cancelled cur)) 2))
                        (begin
                          (%fxatom-set-seq! (%fctok-cancelled cur) 2)
                          (set! kids (%fctok-children cur))
                          (%fctok-children-set! cur '())
                          (set! wfk (%fctok-waiter-fk cur))
                          (if wfk (%fctok-waiter-fk-set! cur #f))
                          (set! ch (%fctok-done-ch cur))
                          (set! sels (%fctok-sel-rx cur))
                          (if (pair? sels) (%fctok-sel-rx-set! cur '()))))
                    (%spin-unlock! lock)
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
                    (if ch (fiber-channel-close! ch))
                    (let swake ((ss sels))
                      (if (pair? ss)
                          (begin
                            (%ch-sel-wake-entry! (car ss))
                            (swake (cdr ss)))))
                    (loop (if (pair? kids) (append kids rest) rest))))))))
  #!void)

(define (%fctok-park-on-sched! ctx raw-k tok)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%fctok-lock tok))
         (canc (%fctok-cancelled tok))
         (parked? #f)
         (done? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (cond
      ((fx= (%fxatom-load-acq canc) 2)
       (set! done? #t))
      ((and (not (%fctok-waiter-fk tok))
            (not (%fctok-done-ch tok)))
       (if (%fctok-mark-watched! tok)
           (begin
             (%fctok-waiter-fk-set! tok fk)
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

(define (%fctok-park-cont! raw-k tok)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fctok-park-on-sched! ctx raw-k tok)))

(define (%fctok-park-timeout-on-sched! ctx raw-k args)
  (let* ((tok (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%fctok-lock tok))
         (canc (%fctok-cancelled tok))
         (parked? #f)
         (status 'fallback))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (cond
      ((fx= (%fxatom-load-acq canc) 2)
       (set! status #t))
      ((and (not (%fctok-waiter-fk tok))
            (not (%fctok-done-ch tok)))
       (if (%fctok-mark-watched! tok)
           (begin
             (%fctok-waiter-fk-set! tok entry)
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
                        (if (eq? (%fctok-waiter-fk tok) entry)
                            (%fctok-waiter-fk-set! tok #f))
                        (%spin-unlock! lock)))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (%fctok-park-timeout-cont! raw-k tok info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fctok-park-timeout-on-sched! ctx raw-k (cons tok info))))

(define (fiber-cancel-token-wait! tok #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-cancel-token? tok))
      (error "fiber-cancel-token-wait!: expected fiber-cancel-token" tok))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-cancel-token-wait!: expected non-negative real timeout or #f" timeout-secs))
  (cond
    ((fx= (%fxatom-load-acq (%fctok-cancelled tok)) 2) #t)
    ((and timeout-secs (= timeout-secs 0)) timeout-val)
    (timeout-secs
     (if (%worker-ctx? (%carrier-wctx))
         (let* ((dl-us (%timer-deadline-us timeout-secs))
                (entry (vector (%make-fxatom 0) #f #f))
                (tbox (cons #f #f))
                (info (vector entry dl-us tbox))
                (res (##continuation-capture %fctok-park-timeout-cont! tok info)))
           (if (car tbox)
               (begin
                 (%timer-cancel! (car tbox))
                 (set-car! tbox #f)))
           (cond
             ((eq? res #t) #t)
             ((eq? res #f)
              (let ((lock (%fctok-lock tok)))
                (%spin-lock! lock)
                (if (eq? (%fctok-waiter-fk tok) entry)
                    (%fctok-waiter-fk-set! tok #f))
                (%spin-unlock! lock))
              timeout-val)
             (else
              (if (fx= (%fxatom-load-acq (%fctok-cancelled tok)) 2)
                  #t
                  (let ((rem-us (fx- dl-us (%timer-now-us))))
                    (if (fx<= rem-us 0)
                        timeout-val
                        (let ((ch (fiber-cancel-token-channel tok)))
                          (fiber-select
                            (recv: ch (_) #t)
                            (timeout: (* rem-us 1e-6) timeout-val)))))))))
         (let ((ch (fiber-cancel-token-channel tok)))
           (fiber-select
             (recv: ch (_) #t)
             (timeout: timeout-secs timeout-val)))))
    ((%worker-ctx? (%carrier-wctx))
     (let ((already? (##continuation-capture %fctok-park-cont! tok)))
       (if (not already?)
           (fiber-recv! (fiber-cancel-token-channel tok)))
       #t))
    (else
     (fiber-recv! (fiber-cancel-token-channel tok))
     #t)))

(define (%fctok-detach-child! parent child)
  (let ((lock (%fctok-lock parent)))
    (%spin-lock! lock)
    (let lp ((cur (%fctok-children parent)) (prev #f))
      (cond
        ((null? cur) #!void)
        ((eq? (car cur) child)
         (if prev
             (set-cdr! prev (cdr cur))
             (%fctok-children-set! parent (cdr cur))))
        (else (lp (cdr cur) cur))))
    (%spin-unlock! lock)))

;; Scoped cooperative cancellation deadline (zero nursery allocation):
;; creates a fresh `fiber-cancel-token` (or child of optional `parent`), arms a
;; sharded min-heap timer that cancels only the scoped token after `seconds`,
;; invokes `(proc tok)`, and disarms the timer + detaches from `parent` via
;; `with-finally` on normal or exceptional exit.
(define (with-fiber-cancel-timeout seconds proc #!optional (parent #f))
  (if (or (not (real? seconds)) (< seconds 0))
      (error "with-fiber-cancel-timeout: expected non-negative real seconds" seconds))
  (if (not (procedure? proc))
      (error "with-fiber-cancel-timeout: expected procedure" proc))
  (if (and parent (not (fiber-cancel-token? parent)))
      (error "with-fiber-cancel-timeout: expected fiber-cancel-token or #f" parent))
  (if (or (= seconds 0)
          (and parent (fiber-cancel-token-cancelled? parent)))
      (let ((tok (make-fiber-cancel-token)))
        (%fxatom-set-seq! (%fctok-cancelled tok) 2)
        (proc tok))
      (let* ((ctx (%current-wctx))
             (tok (if parent (fiber-cancel-token-child parent) (make-fiber-cancel-token))))
        (if (fiber-cancel-token-cancelled? tok)
            (proc tok)
            (let ((tnode (%timer-schedule-rel! (%wctx-sched ctx)
                                               seconds
                                               'cancel-token
                                               tok)))
              (if parent
                  (with-finally
                   (lambda () (proc tok))
                   (lambda ()
                     (%timer-cancel! tnode)
                     (%fctok-detach-child! parent tok)))
                  (%with-finally-1
                   (lambda () (proc tok))
                   %timer-cancel!
                   tnode)))))))

;;;============================================================================

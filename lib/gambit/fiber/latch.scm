;;;============================================================================

;;; File: "latch.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Lock-Free Waiter-Bit Countdown Latch (fiber-latch)

;;;----------------------------------------------------------------------------
;;; Lock-Free Countdown Latch (fiber-latch)
;;;
;;; Monotonic atomic countdown clamped at 0 with zero eager channel allocation:
;;; single-waiter `fiber-latch-wait!` parks directly in `waiter-fk`, while
;;; multi-waiter waits and `fiber-latch-channel` lazily materialize a broadcast
;;; `done-ch` on demand (and close it immediately if count already reached 0).

(define-type fiber-latch
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000010
  constructor: %make-fiber-latch
  predicate: fiber-latch?
  (count     %flatch-count)                             ;; 128B-padded fxatom: (remaining << 1) | has_waiters
  (lock      %flatch-lock)                              ;; fxatom spinlock for waiter-fk / done-ch / sel-rx
  (waiter-fk %flatch-waiter-fk %flatch-waiter-fk-set!)  ;; single parked %fiber-k or #f
  (done-ch   %flatch-done-ch   %flatch-done-ch-set!)    ;; lazily created broadcast channel or #f
  (sel-rx    %flatch-sel-rx    %flatch-sel-rx-set!))    ;; list of 4-state fiber-select entries

(define (make-fiber-latch initial-count)
  (if (or (not (fixnum? initial-count)) (fx< initial-count 0))
      (error "make-fiber-latch: expected non-negative fixnum count" initial-count))
  (%make-fiber-latch
   (%make-padded-fxatom (fxarithmetic-shift-left initial-count 1))
   (%make-fxatom 0) #f #f '()))

(define (fiber-latch-count latch)
  (if (not (fiber-latch? latch))
      (error "fiber-latch-count: expected fiber-latch" latch))
  (fxarithmetic-shift-right (%fxatom-load-acq (%flatch-count latch)) 1))

;; Must be called under `(%flatch-lock latch)`.
;; Sets bit 0 (`has_waiters`) via seq_cst CAS while `remaining > 0` (`w >= 2`);
;; returns #t if waiter bit is active while remaining > 0, or #f if already 0.
(define (%flatch-mark-waiters! latch)
  (let ((cnt (%flatch-count latch)))
    (let loop ()
      (let ((w (%fxatom-load-seq cnt)))
        (cond
          ((fx< w 2) #f)
          ((not (fx= (fxand w 1) 0)) #t)
          ((fx= (%fxatom-cas-seq! cnt w (fxior w 1)) w) #t)
          (else (loop)))))))

(define (fiber-latch-channel latch)
  (if (not (fiber-latch? latch))
      (error "fiber-latch-channel: expected fiber-latch" latch))
  (let ((lock (%flatch-lock latch))
        (ch #f))
    (%spin-lock! lock)
    (set! ch (%flatch-done-ch latch))
    (%spin-unlock! lock)
    (if ch
        ch
        (let ((fresh (make-fiber-channel 0))
              (done? #f))
          (if (fx< (%fxatom-load-acq (%flatch-count latch)) 2)
              (fiber-channel-close! fresh))
          (%spin-lock! lock)
          (let ((cur (%flatch-done-ch latch)))
            (if cur
                (set! ch cur)
                (begin
                  (set! ch fresh)
                  (%flatch-done-ch-set! latch fresh))))
          (set! done? (not (%flatch-mark-waiters! latch)))
          (%spin-unlock! lock)
          (if done?
              (fiber-channel-close! ch))
          ch))))

;; Atomically decrements packed latch `(remaining << 1) | has_waiters` by delta
;; (clamped at 0) while preserving bit 0 (`has_waiters`).
;; Returns:
;;   0 = did not cross >0 -> 0
;;   1 = uniquely crossed >0 -> 0 with has_waiters == 0 (zero lock needed!)
;;   2 = uniquely crossed >0 -> 0 with has_waiters == 1 (wake waiters under lock)
(define (%flatch-countdown-c! latch delta)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___WORD ___d = ___INT(___ARG2);
     ___WORD ___cur = ___atomic_word_load(___p, 1);
     for (;;) {
       ___WORD ___w = ___INT(___cur);
       ___WORD ___rem = ___w >> 1;
       if (___rem <= 0) { ___RESULT = ___FIX(0); break; }
       ___WORD ___wb = ___w & 1;
       ___WORD ___nxt_rem = (___rem <= ___d) ? 0 : (___rem - ___d);
       ___WORD ___nxt = (___nxt_rem << 1) | ___wb;
       ___WORD ___old = ___atomic_word_cas(___p, ___cur, ___FIX(___nxt), (___nxt_rem == 0) ? 4 : 2);
       if (___old == ___cur) {
         ___RESULT = (___nxt_rem == 0) ? ___FIX(___wb ? 2 : 1) : ___FIX(0);
         break;
       }
       ___cur = ___old;
     }"
    latch delta)
   (let ((cnt (%flatch-count latch)))
     (let loop ()
       (let* ((w (%fxatom-load-acq cnt))
              (rem (fxarithmetic-shift-right w 1)))
         (if (fx<= rem 0)
             0
             (let* ((wb (fxand w 1))
                    (nxt-rem (if (fx<= rem delta) 0 (fx- rem delta)))
                    (nxt (fxior (fxarithmetic-shift-left nxt-rem 1) wb)))
               (if (fx= (%fxatom-cas-seq! cnt w nxt) w)
                   (if (fx= nxt-rem 0) (if (fx= wb 0) 1 2) 0)
                   (loop)))))))))

(define (fiber-latch-count-down! latch #!optional (delta 1))
  (if (not (fiber-latch? latch))
      (error "fiber-latch-count-down!: expected fiber-latch" latch))
  (if (or (not (fixnum? delta)) (fx< delta 0))
      (error "fiber-latch-count-down!: expected non-negative fixnum delta" delta))
  (if (fx= delta 0)
      #f
      (let ((rc (%flatch-countdown-c! latch delta)))
        (cond
          ((fx= rc 0) #f)
          ((fx= rc 1) #t)
          (else
           (let ((lock (%flatch-lock latch))
                 (wfk #f)
                 (ch #f)
                 (sels '()))
             (%spin-lock! lock)
             (set! wfk (%flatch-waiter-fk latch))
             (if wfk (%flatch-waiter-fk-set! latch #f))
             (set! ch (%flatch-done-ch latch))
             (set! sels (%flatch-sel-rx latch))
             (if (pair? sels) (%flatch-sel-rx-set! latch '()))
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
             (if ch
                 (fiber-channel-close! ch))
             (let swake ((ss sels))
               (if (pair? ss)
                   (begin
                     (%ch-sel-wake-entry! (car ss))
                     (swake (cdr ss)))))
             #t))))))

(define (%flatch-park-on-sched! ctx raw-k latch)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%flatch-lock latch))
         (parked? #f)
         (done? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (cond
      ((not (%flatch-mark-waiters! latch))
       (set! done? #t))
      ((and (not (%flatch-waiter-fk latch))
            (not (%flatch-done-ch latch)))
       (%flatch-waiter-fk-set! latch fk)
       (set! parked? #t))
      (else #!void))
    (%spin-unlock! lock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k done?)))))

(define (%flatch-park-cont! raw-k latch)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %flatch-park-on-sched! ctx raw-k latch)))

(define (%flatch-park-timeout-on-sched! ctx raw-k args)
  (let* ((latch (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%flatch-lock latch))
         (parked? #f)
         (status 'fallback))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (cond
      ((not (%flatch-mark-waiters! latch))
       (set! status #t))
      ((and (not (%flatch-waiter-fk latch))
            (not (%flatch-done-ch latch)))
       (%flatch-waiter-fk-set! latch entry)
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
                        (if (eq? (%flatch-waiter-fk latch) entry)
                            (%flatch-waiter-fk-set! latch #f))
                        (%spin-unlock! lock)))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (%flatch-park-timeout-cont! raw-k latch info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %flatch-park-timeout-on-sched! ctx raw-k (cons latch info))))

(define (fiber-latch-wait! latch)
  (if (not (fiber-latch? latch))
      (error "fiber-latch-wait!: expected fiber-latch" latch))
  (if (fx>= (%fxatom-load-acq (%flatch-count latch)) 2)
      (if (%worker-ctx? (%carrier-wctx))
          (let ((already-done? (##continuation-capture %flatch-park-cont! latch)))
            (if (not already-done?)
                (fiber-recv! (fiber-latch-channel latch))))
          (fiber-recv! (fiber-latch-channel latch))))
  #!void)

(define (fiber-latch-wait-timeout! latch timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-latch? latch))
      (error "fiber-latch-wait-timeout!: expected fiber-latch" latch))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-latch-wait-timeout!: expected non-negative real timeout" timeout-secs))
  (cond
    ((fx< (%fxatom-load-acq (%flatch-count latch)) 2) #t)
    ((= timeout-secs 0) timeout-val)
    ((%worker-ctx? (%carrier-wctx))
     (let* ((deadline (+ (real-time) timeout-secs))
            (entry (vector (%make-fxatom 0) #f #f))
            (tbox (cons #f #f))
            (info (vector entry deadline tbox))
            (res (##continuation-capture %flatch-park-timeout-cont! latch info)))
       (if (car tbox)
           (begin
             (%timer-cancel! (car tbox))
             (set-car! tbox #f)))
       (cond
         ((eq? res #t) #t)
         ((eq? res #f)
          (let ((lock (%flatch-lock latch)))
            (%spin-lock! lock)
            (if (eq? (%flatch-waiter-fk latch) entry)
                (%flatch-waiter-fk-set! latch #f))
            (%spin-unlock! lock))
          timeout-val)
         (else
          (if (fx< (%fxatom-load-acq (%flatch-count latch)) 2)
              #t
              (let ((rem (- deadline (real-time))))
                (if (<= rem 0.0)
                    timeout-val
                    (let ((ch (fiber-latch-channel latch)))
                      (fiber-select
                        (recv: ch (_) #t)
                        (timeout: rem timeout-val))))))))))
    (else
     (let ((ch (fiber-latch-channel latch)))
       (fiber-select
         (recv: ch (_) #t)
         (timeout: timeout-secs timeout-val))))))

;;;============================================================================

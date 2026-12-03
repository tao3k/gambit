;;;============================================================================

;;; File: "select.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Multi-Channel Fair fiber-select & Single-Channel Timed Parking

;; Direct single-channel 4-state Dekker timed park for fiber-recv-timeout!
;; and fiber-send-timeout! (zero ops-vec / regs-list / call-with-values overhead).
(define (%ch-single-unregister! ch send? entry)
  (let ((lock (%ch-lock ch)))
    (%spin-lock! lock)
    (if send?
        (begin
          (let rm ((cur (%ch-sel-send-waiters ch)) (prev #f))
            (cond
              ((null? cur) #!void)
              ((eq? (car cur) entry)
               (if prev
                   (set-cdr! prev (cdr cur))
                   (%ch-sel-send-waiters-set! ch (cdr cur)))
               (let ((txw (%ch-tx-waiters ch)))
                 (%fxatom-set-seq! txw (fx- (##vector-ref txw 0) 1))))
              (else (rm (cdr cur) cur))))
          (if (and (%wq-empty? (%ch-send-waiters ch))
                   (null? (%ch-sel-send-waiters ch))
                   (not (##vector-ref (%ch-tx-waiters ch) 1)))
              (begin
                (%ch-clear-tx-wait-bit! ch)
                (if (##vector-ref (%ch-tx-waiters ch) 1)
                    (%ch-set-tx-wait-bit! ch)))))
        (begin
          (let rm ((cur (%ch-sel-recv-waiters ch)) (prev #f))
            (cond
              ((null? cur) #!void)
              ((eq? (car cur) entry)
               (if prev
                   (set-cdr! prev (cdr cur))
                   (%ch-sel-recv-waiters-set! ch (cdr cur)))
               (let ((rxw (%ch-rx-waiters ch)))
                 (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))))
              (else (rm (cdr cur) cur))))
          (if (and (%wq-empty? (%ch-recv-waiters ch))
                   (null? (%ch-sel-recv-waiters ch))
                   (not (##vector-ref (%ch-rx-waiters ch) 1))
                   (not (##vector-ref (%ch-rx-waiters ch) 2)))
              (begin
                (%ch-clear-rx-wait-bit! ch)
                (if (or (##vector-ref (%ch-rx-waiters ch) 1)
                        (##vector-ref (%ch-rx-waiters ch) 2))
                    (%ch-set-rx-wait-bit! ch))))))
    (%spin-unlock! lock)))

;; Pop and claim the first live 5-state timed rendezvous entry (vector?) from
;; ch's sel-send-waiters (send-list? = #t) or sel-recv-waiters (send-list? = #f).
;; Must be called under ch.lock. Returns (cons fk-or-'early entry) or #f.
(define (%ch-unbuf-pop-timed-locked! ch send-list?)
  (let lp ((cur (if send-list? (%ch-sel-send-waiters ch) (%ch-sel-recv-waiters ch)))
           (prev #f))
    (cond
      ((null? cur) #f)
      ((vector? (car cur))
       (let ((e (car cur))
             (nxt (cdr cur)))
         (if prev
             (set-cdr! prev nxt)
             (if send-list?
                 (%ch-sel-send-waiters-set! ch nxt)
                 (%ch-sel-recv-waiters-set! ch nxt)))
         (let ((wc (if send-list? (%ch-tx-waiters ch) (%ch-rx-waiters ch))))
           (%fxatom-set-seq! wc (fx- (##vector-ref wc 0) 1)))
         (let ((c (%timed-entry-claim! e)))
           (if c
               (cons c e)
               (lp nxt prev)))))
      (else (lp (cdr cur) cur)))))

;; Unbuffered (cap == 0) direct timed send park continuation:
;; entry = #(est fk #f val); on handoff returns #t, on close returns %CH-RETRY, on timeout #f.
(define (%ch-unbuf-park-send-timeout-on-sched! ctx raw-k args)
  (let* ((ch (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (val (vector-ref info 0))
         (entry (vector-ref info 1))
         (deadline (vector-ref info 2))
         (tbox (vector-ref info 3))
         (est (vector-ref entry 0))
         (lock (%ch-lock ch))
         (rwq (%ch-recv-waiters ch))
         (parked? #f)
         (direct-res #f)
         (wake-rk #f)
         (wake-sel #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (cond
      ((%ch-closed-seq? ch)
       (set! direct-res %CH-RETRY))
      ((not (%wq-empty? rwq))
       (set! wake-rk (%wq-pop! rwq))
       (set! direct-res #t))
      (else
       (let ((hit (%ch-unbuf-pop-timed-locked! ch #f)))
         (if hit
             (let ((c (car hit))
                   (e2 (cdr hit)))
               (if (eq? c 'early)
                   (vector-set! e2 3 val)
                   (set! wake-rk c))
               (set! direct-res #t))
             (begin
               (%ch-sel-send-waiters-set! ch (cons entry (%ch-sel-send-waiters ch)))
               (let ((txw (%ch-tx-waiters ch)))
                 (%fxatom-set-seq! txw (fx+ (##vector-ref txw 0) 1)))
               (let ((sr (%ch-sel-recv-waiters ch)))
                 (if (and (pair? sr) (pair? (car sr)))
                     (begin
                       (set! wake-sel (car sr))
                       (%ch-sel-recv-waiters-set! ch (cdr sr))
                       (let ((rxw (%ch-rx-waiters ch)))
                         (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))))))
               (set! parked? #t))))))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (if wake-rk
              (begin
                (%fk-val-set! wake-rk val)
                (%wake-fk! wake-rk)))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k direct-res))
        (begin
          (if wake-sel (%ch-sel-wake-entry! wake-sel))
          (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
            (set-car! tbox tn)
            (let ((prev (%fxatom-cas-seq! est 0 1)))
              (if (fx= prev 0)
                  (%sched-switch-next! ctx)
                  (begin
                    (%timer-cancel! tn)
                    (set-car! tbox #f)
                    (if (fx= prev 3)
                        (begin (%spin-lock! lock) (%spin-unlock! lock))
                        (%ch-single-unregister! ch #t entry))
                    (%free-fk! ctx fk)
                    (if tc (%set-tc! tc))
                    (%return-oneshot! raw-k
                      (if (fx= prev 3)
                          (if (eq? (vector-ref entry 3) %CH-RETRY) %CH-RETRY #t)
                          #f))))))))))

(define (%ch-unbuf-park-send-timeout-cont! raw-k ch info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %ch-unbuf-park-send-timeout-on-sched! ctx raw-k (cons ch info))))

;; Unbuffered (cap == 0) direct timed recv park continuation:
;; entry = #(est fk %CH-EMPTY #f); on handoff returns payload, on close #!eof, on timeout %CH-EMPTY.
(define (%ch-unbuf-park-recv-timeout-on-sched! ctx raw-k args)
  (let* ((ch (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%ch-lock ch))
         (swq (%ch-send-waiters ch))
         (parked? #f)
         (direct-res %CH-EMPTY)
         (wake-sk #f)
         (wake-sel #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (cond
      ((not (%wq-empty? swq))
       (let ((sk (%wq-pop! swq)))
         (set! direct-res (%fk-val sk))
         (set! wake-sk sk)))
      (else
       (let ((hit (%ch-unbuf-pop-timed-locked! ch #t)))
         (if hit
             (let ((c (car hit))
                   (e2 (cdr hit)))
               (set! direct-res (vector-ref e2 3))
               (if (eq? c 'early)
                   (vector-set! e2 3 #t)
                   (set! wake-sk c)))
             (if (%ch-closed-seq? ch)
                 (set! direct-res #!eof)
                 (begin
                   (%ch-sel-recv-waiters-set! ch (cons entry (%ch-sel-recv-waiters ch)))
                   (let ((rxw (%ch-rx-waiters ch)))
                     (%fxatom-set-seq! rxw (fx+ (##vector-ref rxw 0) 1)))
                   (let ((ss (%ch-sel-send-waiters ch)))
                     (if (and (pair? ss) (pair? (car ss)))
                         (begin
                           (set! wake-sel (car ss))
                           (%ch-sel-send-waiters-set! ch (cdr ss))
                           (let ((txw (%ch-tx-waiters ch)))
                             (%fxatom-set-seq! txw (fx- (##vector-ref txw 0) 1))))))
                   (set! parked? #t)))))))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (if wake-sk
              (begin
                (%fk-val-set! wake-sk #t)
                (%wake-fk! wake-sk)))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k direct-res))
        (begin
          (if wake-sel (%ch-sel-wake-entry! wake-sel))
          (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
            (set-car! tbox tn)
            (let ((prev (%fxatom-cas-seq! est 0 1)))
              (if (fx= prev 0)
                  (%sched-switch-next! ctx)
                  (begin
                    (%timer-cancel! tn)
                    (set-car! tbox #f)
                    (if (fx= prev 3)
                        (begin (%spin-lock! lock) (%spin-unlock! lock))
                        (%ch-single-unregister! ch #f entry))
                    (%free-fk! ctx fk)
                    (if tc (%set-tc! tc))
                    (%return-oneshot! raw-k
                      (if (fx= prev 3)
                          (let ((v (vector-ref entry 3)))
                            (if (eq? v %CH-RETRY) #!eof v))
                          %CH-EMPTY))))))))))

(define (%ch-unbuf-park-recv-timeout-cont! raw-k ch info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %ch-unbuf-park-recv-timeout-on-sched! ctx raw-k (cons ch info))))

(define (%ch-single-park-timeout-on-sched! ctx raw-k args)
  (let* ((ch (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (send? (vector-ref info 0))
         (entry (vector-ref info 1))
         (deadline (vector-ref info 2))
         (tbox (vector-ref info 3))
         (state (car entry))
         (lock (%ch-lock ch)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (set-cdr! entry fk)
    (%spin-lock! lock)
    (if send?
        (let ((txw (%ch-tx-waiters ch)))
          (%ch-sel-send-waiters-set! ch (cons entry (%ch-sel-send-waiters ch)))
          (%fxatom-set-seq! txw (fx+ (##vector-ref txw 0) 1))
          (%ch-set-tx-wait-bit! ch))
        (let ((rxw (%ch-rx-waiters ch)))
          (%ch-sel-recv-waiters-set! ch (cons entry (%ch-sel-recv-waiters ch)))
          (%fxatom-set-seq! rxw (fx+ (##vector-ref rxw 0) 1))
          (%ch-set-rx-wait-bit! ch)))
    (%spin-unlock! lock)
    (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'select entry)))
      (set-car! tbox tn)
      (%seq-cst-fence!)
      (let ((ready? (if send?
                        (or (%ch-closed-seq? ch) (%select-reg-ready? 'send ch))
                        (%select-reg-ready? 'recv ch))))
        (if ready?
            (begin
              (%fxatom-set-seq! state 3)
              (%timer-cancel! tn)
              (set-car! tbox #f)
              (%ch-single-unregister! ch send? entry)
              (%free-fk! ctx fk)
              (if tc (%set-tc! tc))
              (%return-oneshot! raw-k 'aborted))
            (if (fx= (%fxatom-cas-seq! state 0 1) 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (%ch-single-unregister! ch send? entry)
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k 'aborted))))))))

(define (%ch-single-park-timeout-cont! raw-k ch info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %ch-single-park-timeout-on-sched! ctx raw-k (cons ch info))))

;; Multi-channel Dekker park continuation (4-state protocol):
;;   0 = REGISTERING  (registering across channels; wakers transition 0 -> 3 without waking fk)
;;   1 = PARKED       (all registrations complete; wakers CAS 1 -> 2 and call %wake-fk!)
;;   2 = CLAIMED      (fk woken exactly once)
;;   3 = EARLY_SIGNAL (signaled during registration; this fiber aborts & unregisters cleanly)
;; `park-info` is either #f (no timeout, no I/O) or #(deadline tnode io-gens).
(define (%select-park-on-sched! ctx raw-k args)
  (let* ((regs (vector-ref args 0))
         (entry (vector-ref args 1))
         (park-info (vector-ref args 2))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (car entry))
         (deadline (and park-info (vector-ref park-info 0)))
         (io-gens (and park-info (vector-ref park-info 2))))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (set-cdr! entry fk)
    (let ((reg-res (%select-register-all! regs entry io-gens)))
      (if (not (eq? reg-res #t))
          ;; Zero-syscall edge-epoch Dekker early abort: unregister ONLY the prefix
          ;; arms that registered before the ready/closed FD, skipping timer & switch.
          (begin
            (%fxatom-set-seq! state 3)
            (if (pair? reg-res)
                (%select-unregister-all! reg-res entry))
            (%free-fk! ctx fk)
            (if tc (%set-tc! tc))
            (%return-oneshot! raw-k 'aborted))
          (begin
            (if deadline
                (vector-set! park-info 1 (%timer-schedule! (%wctx-sched ctx) deadline 'select entry)))
            (%seq-cst-fence!)
            (let rchk ((rs regs))
              (cond
                ((null? rs)
                 (if (and deadline (fx>= (%timer-now-us) deadline))
                     (begin
                       (%fxatom-set-seq! state 3)
                       (let ((tn (vector-ref park-info 1)))
                         (if tn
                             (begin
                               (%timer-cancel! tn)
                               (vector-set! park-info 1 #f))))
                       (%select-unregister-all! regs entry)
                       (%free-fk! ctx fk)
                       (if tc (%set-tc! tc))
                       (%return-oneshot! raw-k 'aborted))
                     ;; Transition REGISTERING (0) -> PARKED (1). If a channel, I/O poller,
                     ;; or timer already set EARLY_SIGNAL (3) during registration, abort directly.
                     (if (fx= (%fxatom-cas-seq! state 0 1) 0)
                         (if (and (not (%wctx-lifo ctx))
                                  (%dq-empty-rlx? (%wctx-dq ctx))
                                  (not (fx= (fxand (%wctx-ticks ctx) 15) 15)))
                             (%worker-dispatch ctx 0)
                             (%sched-switch-next! ctx))
                         (begin
                           (if park-info
                               (let ((tn (vector-ref park-info 1)))
                                 (if tn
                                     (begin
                                       (%timer-cancel! tn)
                                       (vector-set! park-info 1 #f)))))
                           (%select-unregister-all! regs entry)
                           (%free-fk! ctx fk)
                           (if tc (%set-tc! tc))
                           (%return-oneshot! raw-k 'aborted)))))
                ((%select-reg-ready? (vector-ref (car rs) 0) (vector-ref (car rs) 1))
                 ;; Still in REGISTERING (0) or EARLY_SIGNAL (3) — no waker can call %wake-fk!
                 (%fxatom-set-seq! state 3)
                 (if park-info
                     (let ((tn (vector-ref park-info 1)))
                       (if tn
                           (begin
                             (%timer-cancel! tn)
                             (vector-set! park-info 1 #f)))))
                 (%select-unregister-all! regs entry)
                 (%free-fk! ctx fk)
                 (if tc (%set-tc! tc))
                 (%return-oneshot! raw-k 'aborted))
                (else
                 (rchk (cdr rs))))))))))

(define (%select-park-cont! raw-k regs entry park-info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %select-park-on-sched! ctx raw-k
     (vector regs entry park-info))))

;; Fair rotating non-blocking poll across ops vector of length n (0 <= start < n).
;; When `io-gens` is non-#f, snapshots each TCP endpoint's C-slab readiness epoch
;; BEFORE the non-blocking accept/read syscall for zero-syscall Dekker parking.
;; Returns (values idx val) on hit, or (values -1 %SEL-EMPTY) if none ready.
(define (%select-try-poll! ops-vec n start io-gens)
  (let ((last (fx- n 1)))
    (let loop ((step 0) (idx start))
      (if (fx= step n)
          (values -1 %SEL-EMPTY)
          (let* ((op (vector-ref ops-vec idx))
                 (kind (car op))
                 (next-idx (if (fx= idx last) 0 (fx+ idx 1))))
            (if (eq? kind 'recv)
                (let ((ch (cdr op)))
                  (if io-gens
                      (cond
                        ((fiber-tcp-stream? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%ftcps-sched ch) (%ftcps-fd ch) #f)))
                        ((fiber-tcp-listener? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%ftcpl-sched ch) (%ftcpl-fd ch) #f)))
                        ((fiber-udp-socket? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%fudp-sched ch) (%fudp-fd ch) #f)))
                        ((fiber-unix-stream? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%funixs-sched ch) (%funixs-fd ch) #f)))
                        ((fiber-unix-listener? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%funixl-sched ch) (%funixl-fd ch) #f)))
                        ((fiber-fd-stream? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%ffds-sched ch) (%ffds-fd ch) #f)))
                        ((fiber-stream-reader? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%fstrr-sched ch) (%fstrr-fd ch) #f)))))
                  (let ((v (%select-try-recv! ch %SEL-EMPTY)))
                    (if (not (eq? v %SEL-EMPTY))
                        (values idx v)
                        (loop (fx+ step 1) next-idx))))
                (let* ((ch (cadr op))
                       (val (caddr op)))
                  (if (fiber-try-send! ch val)
                      (values idx #t)
                      (loop (fx+ step 1) next-idx)))))))))

;; Build deduplicated #(kind ch idx) registration list lazily (only when parking).
(define (%select-build-regs ops-vec n)
  (let loop ((i 0) (regs '()))
    (if (fx= i n)
        regs
        (let* ((op (vector-ref ops-vec i))
               (kind (car op))
               (ch (if (eq? kind 'recv) (cdr op) (cadr op))))
          (let dup ((rs regs))
            (cond
              ((null? rs) (loop (fx+ i 1) (cons (vector kind ch i) regs)))
              ((and (eq? (vector-ref (car rs) 0) kind)
                    (eq? (vector-ref (car rs) 1) ch))
               (loop (fx+ i 1) regs))
              (else (dup (cdr rs)))))))))

(define (%select-tcp4-unreg-prefix! sched entry cnt s0 s1 s2 s3)
  (if (fx>= cnt 1) (%io-sel-unregister! sched (%ftcps-fd s0) #f entry))
  (if (fx>= cnt 2) (%io-sel-unregister! sched (%ftcps-fd s1) #f entry))
  (if (fx>= cnt 3) (%io-sel-unregister! sched (%ftcps-fd s2) #f entry))
  (if (fx>= cnt 4) (%io-sel-unregister! sched (%ftcps-fd s3) #f entry)))

(define (%select-tcp4-unreg! ior sched entry k s0 s1 s2 s3)
  (let ((fail (%io-sel-unreg-tcp4-c! ior entry k s0 s1 s2 s3)))
    (if (not (fx= fail 0))
        (begin
          (if (not (fx= (fxand fail 1) 0)) (%io-sel-unregister! sched (%ftcps-fd s0) #f entry))
          (if (and (fx>= k 2) (not (fx= (fxand fail 2) 0))) (%io-sel-unregister! sched (%ftcps-fd s1) #f entry))
          (if (and (fx>= k 3) (not (fx= (fxand fail 4) 0))) (%io-sel-unregister! sched (%ftcps-fd s2) #f entry))
          (if (and (fx= k 4) (not (fx= (fxand fail 8) 0))) (%io-sel-unregister! sched (%ftcps-fd s3) #f entry))))))

(define (%select-tcp4-park-on-sched! ctx raw-k args)
  (let* ((ior (vector-ref args 0))
         (entry (vector-ref args 1))
         (k (vector-ref args 2))
         (s0 (vector-ref args 3))
         (s1 (vector-ref args 4))
         (s2 (vector-ref args 5))
         (s3 (vector-ref args 6))
         (io-gens (vector-ref args 7))
         (sched (%wctx-sched ctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (car entry)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (set-cdr! entry fk)
    (let ((rc (%io-sel-reg-tcp4-c! ior entry k s0 s1 s2 s3 io-gens)))
      (cond
        ((fx= rc 1)
         (if (fx= (%fxatom-cas-seq! state 0 1) 0)
             (if (and (not (%wctx-lifo ctx))
                      (%dq-empty-rlx? (%wctx-dq ctx))
                      (not (fx= (fxand (%wctx-ticks ctx) 15) 15)))
                 (%worker-dispatch ctx 0)
                 (%sched-switch-next! ctx))
             (begin
               (%select-tcp4-unreg! ior sched entry k s0 s1 s2 s3)
               (%free-fk! ctx fk)
               (if tc (%set-tc! tc))
               (%return-oneshot! raw-k 'aborted))))
        ((fx= rc 0)
         (%fxatom-set-seq! state 3)
         (%free-fk! ctx fk)
         (if tc (%set-tc! tc))
         (%return-oneshot! raw-k 'aborted))
        ((and (fx>= rc 10) (fx< rc 20))
         (%fxatom-set-seq! state 3)
         (%select-tcp4-unreg-prefix! sched entry (fx- rc 10) s0 s1 s2 s3)
         (%free-fk! ctx fk)
         (if tc (%set-tc! tc))
         (%return-oneshot! raw-k 'aborted))
        (else
         (if (fx>= rc 20)
             (%select-tcp4-unreg-prefix! sched entry (fx- rc 20) s0 s1 s2 s3))
         (%free-fk! ctx fk)
         (if tc (%set-tc! tc))
         (%return-oneshot! raw-k 'fallback))))))

(define (%select-tcp4-park-cont! raw-k args)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %select-tcp4-park-on-sched! ctx raw-k args)))

;; Zero-allocation fast path for 1..4 all-(recv . fiber-tcp-stream) select ops
;; without default or timeout. Uses a single C poll + pre-read r_gen snapshot
;; and fused C registration/unregistration on EAGAIN without building `ops-vec`
;; or dispatching 19 endpoint type predicates.
;; Returns `(values idx val)` on hit/EOF, or `(values -1 %SEL-EMPTY)` to fall
;; through to the generic `fiber-select-ops` path (e.g. error, cross-sched, JS).
(define (%select-tcp4-fast! k s0 s1 s2 s3 biased?)
  (let ((ctx0 (%carrier-wctx)))
    (if (not (%worker-ctx? ctx0))
        (values -1 %SEL-EMPTY)
        (let* ((sched (%wctx-sched ctx0))
               (ior (%sched-io sched)))
          (if (or (not ior)
                  (not (eq? (%ftcps-sched s0) sched))
                  (and (fx>= k 2) (not (eq? (%ftcps-sched s1) sched)))
                  (and (fx>= k 3) (not (eq? (%ftcps-sched s2) sched)))
                  (and (fx= k 4) (not (eq? (%ftcps-sched s3) sched))))
              (values -1 %SEL-EMPTY)
              (let* ((pvec (%ior-ptr-vec ior))
                     (wid (%wctx-wid ctx0))
                     (rx-buf (##vector-ref (%ior-rx-bufs ior) wid))
                     (peer-buf (##vector-ref (%ior-peer-bufs ior) wid))
                     (start (if biased? 0 (%select-fast-start k)))
                     (rc (%io-select-tcp4-poll-c!
                          pvec rx-buf (fxior (fxarithmetic-shift-left start 3) k)
                          s0 s1 s2 s3 peer-buf)))
                (cond
                  ((fx> rc 0)
                   (values (fxarithmetic-shift-right rc 20)
                           (subu8vector rx-buf 0 (fxand rc #xfffff))))
                  ((and (fx< rc 0) (fx> rc -100))
                   (values (fx- (fx- 0 rc) 1) #!eof))
                  ((fx<= rc -100)
                   (values -1 %SEL-EMPTY))
                  (else
                   ;; All k streams returned EAGAIN; copy snapped r_gen epochs before parking
                   (let* ((io-gens (make-vector k -1))
                          (all-distinct?
                           (and (or (fx< k 2) (not (eq? s1 s0)))
                                (or (fx< k 3) (and (not (eq? s2 s0)) (not (eq? s2 s1))))
                                (or (fx< k 4) (and (not (eq? s3 s0)) (not (eq? s3 s1)) (not (eq? s3 s2))))))
                          (park-args (if all-distinct? (vector ior #f k s0 s1 s2 s3 io-gens) #f))
                          (lazy-regs #f))
                     (vector-set! io-gens 0 (s32vector-ref peer-buf 0))
                     (if (fx>= k 2) (vector-set! io-gens 1 (s32vector-ref peer-buf 1)))
                     (if (fx>= k 3) (vector-set! io-gens 2 (s32vector-ref peer-buf 2)))
                     (if (fx= k 4) (vector-set! io-gens 3 (s32vector-ref peer-buf 3)))
                     (let ploop ((round 1) (aborts 0))
                       (let* ((entry (cons (%make-fxatom 0) #f))
                              (res
                               (if all-distinct?
                                   (begin
                                     (vector-set! park-args 1 entry)
                                     (let ((fres (##continuation-capture %select-tcp4-park-cont! park-args)))
                                       (cond
                                         ((eq? fres 'fallback)
                                          (if (not lazy-regs)
                                              (let* ((r0 (list (vector 'recv s0 0)))
                                                     (r1 (if (fx>= k 2) (cons (vector 'recv s1 1) r0) r0))
                                                     (r2 (if (fx>= k 3) (cons (vector 'recv s2 2) r1) r1)))
                                                (set! lazy-regs (if (fx= k 4) (cons (vector 'recv s3 3) r2) r2))))
                                          (let* ((e2 (cons (%make-fxatom 0) #f))
                                                 (sres (##continuation-capture %select-park-cont!
                                                        lazy-regs e2 (vector #f #f io-gens))))
                                            (if (not (eq? sres 'aborted))
                                                (%select-unregister-all! lazy-regs e2))
                                            sres))
                                         ((eq? fres 'aborted) 'aborted)
                                         (else
                                          (%select-tcp4-unreg! ior sched entry k s0 s1 s2 s3)
                                          fres))))
                                   (begin
                                     (if (not lazy-regs)
                                         (let* ((r0 (list (vector 'recv s0 0)))
                                                (r1 (if (and (fx>= k 2) (not (eq? s1 s0))) (cons (vector 'recv s1 1) r0) r0))
                                                (r2 (if (and (fx>= k 3) (not (eq? s2 s0)) (not (eq? s2 s1))) (cons (vector 'recv s2 2) r1) r1)))
                                           (set! lazy-regs (if (and (fx= k 4) (not (eq? s3 s0)) (not (eq? s3 s1)) (not (eq? s3 s2)))
                                                               (cons (vector 'recv s3 3) r2)
                                                               r2))))
                                     (let ((sres (##continuation-capture %select-park-cont!
                                                  lazy-regs entry (vector #f #f io-gens))))
                                       (if (not (eq? sres 'aborted))
                                           (%select-unregister-all! lazy-regs entry))
                                       sres)))))
                         (let* ((ctx (%current-wctx))
                                (wid2 (%wctx-wid ctx))
                                (rx2 (##vector-ref (%ior-rx-bufs ior) wid2))
                                (pb2 (##vector-ref (%ior-peer-bufs ior) wid2))
                                (rstart (if biased? 0 (fxremainder (fx+ start round) k)))
                                (rc2 (%io-select-tcp4-poll-c!
                                      pvec rx2 (fxior (fxarithmetic-shift-left rstart 3) k)
                                      s0 s1 s2 s3 pb2)))
                           (cond
                             ((fx> rc2 0)
                              (values (fxarithmetic-shift-right rc2 20)
                                      (subu8vector rx2 0 (fxand rc2 #xfffff))))
                             ((and (fx< rc2 0) (fx> rc2 -100))
                              (values (fx- (fx- 0 rc2) 1) #!eof))
                             ((fx<= rc2 -100)
                              (values -1 %SEL-EMPTY))
                             (else
                              (vector-set! io-gens 0 (s32vector-ref pb2 0))
                              (if (fx>= k 2) (vector-set! io-gens 1 (s32vector-ref pb2 1)))
                              (if (fx>= k 3) (vector-set! io-gens 2 (s32vector-ref pb2 2)))
                              (if (fx= k 4) (vector-set! io-gens 3 (s32vector-ref pb2 3)))
                              (let ((next-aborts (if (eq? res 'aborted) (fx+ aborts 1) 0)))
                                (if (fx>= next-aborts 4)
                                    (begin
                                      (fiber-yield)
                                      (ploop (fx+ round 1) 0))
                                    (ploop (fx+ round 1) next-aborts)))))))))))))))))

;; Procedural multi-channel select (fair rotating by default, or priority-biased):
;;   ops: list of `(cons 'recv ch)` or `(list 'send ch val)`
;;   default-thunk (optional): invoked when no op is immediately ready
;;   timeout-secs (optional): non-negative real timeout in seconds
;;   timeout-thunk (optional): invoked when timeout expires (defaults to (values -2 #f))
;;   biased? (optional): when #t, always polls arms strictly in declaration order 0..n-1
;; Returns `(values idx val)` for the winning op (or default/timeout thunk result).
(define (fiber-select-ops ops
                          #!optional
                          (default-thunk #f)
                          (timeout-secs #f)
                          (timeout-thunk #f)
                          (biased? #f))
  (if (and default-thunk (not (procedure? default-thunk)))
      (error "fiber-select-ops: default-thunk must be a procedure or #f" default-thunk))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-select-ops: timeout-secs must be a non-negative real or #f" timeout-secs))
  (if (and timeout-thunk (not (procedure? timeout-thunk)))
      (error "fiber-select-ops: timeout-thunk must be a procedure or #f" timeout-thunk))
  (if (and default-thunk timeout-secs)
      (error "fiber-select-ops: cannot specify both default and timeout"))
  (if (null? ops)
      (cond
        (default-thunk (default-thunk))
        (timeout-secs
         (fiber-sleep! timeout-secs)
         (if timeout-thunk (timeout-thunk) (values -2 #f)))
        (else
         (error "fiber-select-ops: empty ops list without default or timeout")))
      (let ((tcp4-hit-idx -1)
            (tcp4-hit-val %SEL-EMPTY))
        (if (and (not default-thunk)
                 (not timeout-secs)
                 (pair? ops))
            (let ((o0 (car ops)))
              (if (and (pair? o0) (eq? (car o0) 'recv) (fiber-tcp-stream? (cdr o0)))
                  (let ((s0 (cdr o0))
                        (t1 (cdr ops)))
                    (cond
                      ((null? t1)
                       (call-with-values
                        (lambda () (%select-tcp4-fast! 1 s0 #f #f #f biased?))
                        (lambda (i v) (set! tcp4-hit-idx i) (set! tcp4-hit-val v))))
                      ((and (pair? t1) (pair? (car t1)) (eq? (caar t1) 'recv) (fiber-tcp-stream? (cdar t1)))
                       (let ((s1 (cdar t1))
                             (t2 (cdr t1)))
                         (cond
                           ((null? t2)
                            (call-with-values
                             (lambda () (%select-tcp4-fast! 2 s0 s1 #f #f biased?))
                             (lambda (i v) (set! tcp4-hit-idx i) (set! tcp4-hit-val v))))
                           ((and (pair? t2) (pair? (car t2)) (eq? (caar t2) 'recv) (fiber-tcp-stream? (cdar t2)))
                            (let ((s2 (cdar t2))
                                  (t3 (cdr t2)))
                              (cond
                                ((null? t3)
                                 (call-with-values
                                  (lambda () (%select-tcp4-fast! 3 s0 s1 s2 #f biased?))
                                  (lambda (i v) (set! tcp4-hit-idx i) (set! tcp4-hit-val v))))
                                ((and (pair? t3) (null? (cdr t3))
                                      (pair? (car t3)) (eq? (caar t3) 'recv) (fiber-tcp-stream? (cdar t3)))
                                 (call-with-values
                                  (lambda () (%select-tcp4-fast! 4 s0 s1 s2 (cdar t3) biased?))
                                  (lambda (i v) (set! tcp4-hit-idx i) (set! tcp4-hit-val v)))))))))))))))
        (if (fx>= tcp4-hit-idx 0)
            (values tcp4-hit-idx tcp4-hit-val)
            ;; Validate ops and build compact vector (regs built lazily only on park)
            (let* ((n (length ops))
             (ops-vec (make-vector n #f))
             (has-io? #f))
        (let vloop ((xs ops) (i 0))
          (if (pair? xs)
              (let ((op (car xs)))
                (if (not (pair? op))
                    (error "fiber-select-ops: invalid op descriptor" op))
                (let ((kind (car op)))
                  (cond
                    ((eq? kind 'recv)
                     (let ((ch (cdr op)))
                       (cond
                         ((or (fiber-tcp-listener? ch)
                              (fiber-tcp-stream? ch)
                              (fiber-udp-socket? ch)
                              (fiber-unix-listener? ch)
                              (fiber-unix-stream? ch)
                              (fiber-fd-stream? ch)
                              (fiber-stream-reader? ch))
                          (set! has-io? #t))
                         ((and (not (fiber-channel? ch))
                               (not (fiber-unbounded-channel? ch))
                               (not (fiber-oneshot? ch))
                               (not (fiber-watch-receiver? ch))
                               (not (fiber-broadcast-receiver? ch))
                               (not (fiber-cancel-token? ch))
                               (not (fiber-task? ch))
                               (not (fiber-promise? ch))
                               (not (fiber-latch? ch))
                               (not (fiber-join-set? ch))
                               (not (fiber-ticker? ch))
                               (not (fiber-notify? ch)))
                          (error "fiber-select-ops: recv op expected selectable endpoint" ch)))
                       (vector-set! ops-vec i op)))
                    ((eq? kind 'send)
                     (if (not (and (pair? (cdr op)) (pair? (cddr op)) (null? (cdddr op))))
                         (error "fiber-select-ops: send op must be (list 'send ch val)" op))
                     (let ((ch (cadr op)))
                       (if (not (fiber-channel? ch))
                           (error "fiber-select-ops: send op expected fiber-channel" ch))
                       (vector-set! ops-vec i op)))
                    (else
                     (error "fiber-select-ops: unknown op kind (expected 'recv or 'send)" kind))))
                (vloop (cdr xs) (fx+ i 1)))))
        (let ((start (if biased? 0 (%select-fast-start n)))
              (io-gens (if has-io? (make-vector n -1) #f)))
          ;; Fast path: single non-blocking poll pass (zero regs/timer/park allocation)
          (call-with-values
           (lambda () (%select-try-poll! ops-vec n start io-gens))
           (lambda (idx val)
             (if (fx>= idx 0)
                 (values idx val)
                 (cond
                   (default-thunk
                    (default-thunk))
                   ((and timeout-secs (<= timeout-secs 0))
                    (if timeout-thunk (timeout-thunk) (values -2 #f)))
                   (else
                    ;; Zero-lock micro-re-poll before paying multi-lock Dekker registration
                    ;; (skipped for async I/O endpoints to avoid wasted EAGAIN syscalls).
                    (let spin ((sp 0))
                      (if (and (not has-io?) (fx< sp 4) (%worker-ctx? (%carrier-wctx)))
                          (begin
                            (%idle-pause-c! sp)
                            (call-with-values
                             (lambda () (%select-try-poll! ops-vec n (if biased? 0 (fxremainder (fx+ start sp 1) n)) #f))
                             (lambda (sidx sval)
                               (if (fx>= sidx 0)
                                   (values sidx sval)
                                   (spin (fx+ sp 1))))))
                          ;; Blocking path: lazily build deduplicated regs and park across endpoints
                          (let ((regs (%select-build-regs ops-vec n))
                                (deadline (if timeout-secs (%timer-deadline-us timeout-secs) #f)))
                            (let ploop ((round 1) (aborts 0))
                              (let ((rstart (if biased? 0 (fxremainder (fx+ start round) n))))
                                (if (%worker-ctx? (%carrier-wctx))
                                    (let* ((entry (cons (%make-fxatom 0) #f))
                                           (park-info (if (or deadline io-gens) (vector deadline #f io-gens) #f))
                                           (res (##continuation-capture %select-park-cont! regs entry park-info)))
                                      (if park-info
                                          (let ((tn (vector-ref park-info 1)))
                                            (if tn
                                                (begin
                                                  (%timer-cancel! tn)
                                                  (vector-set! park-info 1 #f)))))
                                      (if (not (eq? res 'aborted))
                                          (%select-unregister-all! regs entry))
                                      (call-with-values
                                       (lambda () (%select-try-poll! ops-vec n rstart io-gens))
                                       (lambda (idx2 val2)
                                         (cond
                                           ((fx>= idx2 0) (values idx2 val2))
                                           ((and deadline (fx>= (%timer-now-us) deadline))
                                            (if timeout-thunk (timeout-thunk) (values -2 #f)))
                                           (else
                                            (let ((next-aborts (if (eq? res 'aborted) (fx+ aborts 1) 0)))
                                              (if (fx>= next-aborts 4)
                                                  (begin
                                                    (fiber-yield)
                                                    (ploop (fx+ round 1) 0))
                                                  (ploop (fx+ round 1) next-aborts))))))))
                                    (begin
                                      (thread-yield!)
                                      (call-with-values
                                       (lambda () (%select-try-poll! ops-vec n rstart io-gens))
                                       (lambda (idx2 val2)
                                         (cond
                                           ((fx>= idx2 0) (values idx2 val2))
                                           ((and deadline (fx>= (%timer-now-us) deadline))
                                            (if timeout-thunk (timeout-thunk) (values -2 #f)))
                                           (else
                                            (ploop (fx+ round 1) 0)))))))))))))))))))))))

;;;============================================================================

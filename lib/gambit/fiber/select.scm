;;;============================================================================

;;; File: "select.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Multi-Channel Fair Select (fiber-select-ops / fiber-select)
;;;
;;; Uses fair rotating non-blocking polling first (zero allocation on fast hit),
;;; and on contention parks across all watched channels using single-lock-at-a-time
;;; Dekker registration + an atomic one-shot claim CAS (`0 -> 1`) so concurrent
;;; wakes across channels resume the fiber at most once with zero lost wakeups
;;; and exact waiter-count cleanup.

(define %SEL-EMPTY (list 'select-empty))
(define %select-rr-cursor (%make-fxatom 0))

;; Carrier-local fair rotation cursor: eliminates 12-core global atomic
;; cache-line bouncing on every fiber-select call inside run-fibers.
(define (%select-fast-start n)
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (let ((c (fxand (fx+ (%wctx-ticks ctx) 1) #x3fffffff)))
          (%wctx-ticks-set! ctx c)
          (cond
            ((fx= n 2) (fxand c 1))
            ((fx= n 4) (fxand c 3))
            (else (fxremainder c n))))
        (let ((c (fxand (%fxatom-add-acqrel! %select-rr-cursor 1) #x3fffffff)))
          (cond
            ((fx= n 2) (fxand c 1))
            ((fx= n 4) (fxand c 3))
            (else (fxremainder c n)))))))

;; Unified non-blocking receive helper for fiber-select fast-poll & slow-poll
;; supporting all 11 selectable endpoints: fiber-channel,
;; fiber-unbounded-channel, fiber-oneshot, fiber-watch-receiver,
;; fiber-broadcast-receiver, fiber-cancel-token, fiber-task, fiber-promise,
;; fiber-latch, fiber-join-set, and fiber-ticker.
(define (%select-try-recv! ch empty)
  (cond
    ((fiber-channel? ch) (fiber-try-recv! ch empty))
    ((fiber-unbounded-channel? ch) (fiber-unbounded-try-recv! ch empty))
    ((fiber-oneshot? ch) (fiber-oneshot-try-recv! ch empty))
    ((fiber-watch-receiver? ch) (%fwatch-try-recv! ch empty))
    ((fiber-broadcast-receiver? ch) (fiber-broadcast-try-recv! ch empty))
    ((fiber-cancel-token? ch)
     (if (not (fx= (%fxatom-load-acq (%fctok-cancelled ch)) 0)) #t empty))
    ((fiber-task? ch)
     (let ((s (%fxatom-load-acq (%ftask-state ch))))
       (cond
         ((fx= s 1) (%ftask-val ch))
         ((fx= s 2) (raise (%ftask-val ch)))
         (else empty))))
    ((fiber-promise? ch)
     (let ((s (%fxatom-load-acq (%fprom-state ch))))
       (cond
         ((fx= s 2) (%fprom-val ch))
         ((fx= s 3) (raise (%fprom-val ch)))
         (else empty))))
    ((fiber-latch? ch)
     (if (fx= (%fxatom-load-acq (%flatch-count ch)) 0) #t empty))
    ((fiber-join-set? ch)
     (%fjs-try-select-recv! ch empty))
    ((fiber-ticker? ch)
     (fiber-try-recv! (%ftick-ch ch) empty))
    (else
     (error "fiber-select: recv arm expected selectable endpoint" ch))))

;; Dekker readiness probe after seq_cst registration on `ch`.
(define (%select-reg-ready? kind ch)
  (cond
    ((fiber-unbounded-channel? ch)
     (or (not (lf-queue-empty? (%uch-q ch)))
         (let ((s (%fxatom-load-seq (%uch-state ch))))
           (and (not (fx= (fxand s 1) 0))
                (fx= (fxarithmetic-shift-right s 2) 0)))))
    ((fiber-oneshot? ch)
     (let ((s (%fxatom-load-seq (%fos-slot ch))))
       (or (fx= s 2) (fx= s 6))))
    ((fiber-watch-receiver? ch)
     (let* ((w (%fwrx-watch ch))
            (snap (%objbox-load-acq (%fwatch-snap w))))
       (or (fx> (car snap) (%fwrx-seen ch))
           (fx= (fxand (%fxatom-load-seq (%fwatch-state w)) 1) 1))))
    ((fiber-broadcast-receiver? ch)
     (let* ((bc (%fbcrx-bc ch))
            (s (%fxatom-load-seq (%fbc-state bc)))
            (t (fxarithmetic-shift-right s 1)))
       (or (fx< (%fbcrx-next ch) t)
           (fx= (fxand s 1) 1))))
    ((fiber-cancel-token? ch)
     (not (fx= (%fxatom-load-seq (%fctok-cancelled ch)) 0)))
    ((fiber-task? ch)
     (fx> (%fxatom-load-seq (%ftask-state ch)) 0))
    ((fiber-promise? ch)
     (fx>= (%fxatom-load-seq (%fprom-state ch)) 2))
    ((fiber-latch? ch)
     (fx= (%fxatom-load-seq (%flatch-count ch)) 0))
    ((fiber-join-set? ch)
     (%fjs-select-ready? ch))
    ((fiber-ticker? ch)
     (%select-reg-ready? 'recv (%ftick-ch ch)))
    ((eq? kind 'recv)
     (if (%ch-closed-seq? ch)
         #t
         (let ((cap (%ch-cap ch)))
           (if (fx> cap 0)
               (fx> (fxarithmetic-shift-right (%fxatom-load-seq (%ch-tail ch)) 2)
                    (fxarithmetic-shift-right (%fxatom-load-seq (%ch-head ch)) 1))
               (if (%wq-head-acq (%ch-send-waiters ch)) #t #f)))))
    (else
     ;; Closed bounded channel is never send-ready again (avoids spin-abort in multi-arm select)
     (if (%ch-closed-seq? ch)
         #f
         (let ((cap (%ch-cap ch)))
           (if (fx> cap 0)
               (fx< (fx- (fxarithmetic-shift-right (%fxatom-load-seq (%ch-tail ch)) 2)
                         (fxarithmetic-shift-right (%fxatom-load-seq (%ch-head ch)) 1))
                    cap)
               (if (%wq-head-acq (%ch-recv-waiters ch)) #t #f)))))))

;; Register `entry` = (state-atom . fk) on every unique (kind . ch) in `regs`
;; one channel lock at a time (deadlock-free) with seq_cst waiter increments
;; and waiter-bit publication.
(define (%select-register-all! regs entry)
  (let loop ((rs regs))
    (if (pair? rs)
        (let* ((reg (car rs))
               (kind (car reg))
               (ch (cdr reg)))
          (cond
            ((fiber-unbounded-channel? ch)
             (let ((lock (%uch-rx-lock ch)))
               (%spin-lock! lock)
               (%uch-sel-rx-set! ch (cons entry (%uch-sel-rx ch)))
               (%uch-set-rx-wait-bit! (%uch-state ch))
               (%spin-unlock! lock)))
            ((fiber-oneshot? ch)
             (%oneshot-sel-register-c! ch entry))
            ((fiber-watch-receiver? ch)
             (let* ((w (%fwrx-watch ch))
                    (slock (%fwatch-sel-lock w))
                    (scnt (%fwatch-sel-cnt w)))
               (%spin-lock! slock)
               (%fwatch-sel-rx-set! w (cons entry (%fwatch-sel-rx w)))
               (%fxatom-set-seq! scnt (fx+ (##vector-ref scnt 0) 1))
               (%spin-unlock! slock)))
            ((fiber-broadcast-receiver? ch)
             (let* ((bc (%fbcrx-bc ch))
                    (slock (%fbc-sel-lock bc))
                    (scnt (%fbc-sel-cnt bc)))
               (%spin-lock! slock)
               (%fbc-sel-rx-set! bc (cons entry (%fbc-sel-rx bc)))
               (%fxatom-set-seq! scnt (fx+ (##vector-ref scnt 0) 1))
               (%spin-unlock! slock)))
            ((fiber-cancel-token? ch)
             (let ((lock (%fctok-lock ch)))
               (%spin-lock! lock)
               (%fctok-sel-rx-set! ch (cons entry (%fctok-sel-rx ch)))
               (%spin-unlock! lock)))
            ((fiber-task? ch)
             (let ((lock (%ftask-lock ch)))
               (%spin-lock! lock)
               (%ftask-sel-rx-set! ch (cons entry (%ftask-sel-rx ch)))
               (%spin-unlock! lock)))
            ((fiber-promise? ch)
             (let ((lock (%fprom-lock ch)))
               (%spin-lock! lock)
               (%fprom-sel-rx-set! ch (cons entry (%fprom-sel-rx ch)))
               (%spin-unlock! lock)))
            ((fiber-latch? ch)
             (let ((lock (%flatch-lock ch)))
               (%spin-lock! lock)
               (%flatch-sel-rx-set! ch (cons entry (%flatch-sel-rx ch)))
               (%spin-unlock! lock)))
            ((fiber-join-set? ch)
             (let ((lock (%fjs-lock ch)))
               (%spin-lock! lock)
               (%fjs-sel-rx-set! ch (cons entry (%fjs-sel-rx ch)))
               (%spin-unlock! lock)))
            ((fiber-ticker? ch)
             (let* ((tch (%ftick-ch ch))
                    (lock (%ch-lock tch))
                    (rxw (%ch-rx-waiters tch)))
               (%spin-lock! lock)
               (%ch-sel-recv-waiters-set! tch (cons entry (%ch-sel-recv-waiters tch)))
               (%fxatom-set-seq! rxw (fx+ (##vector-ref rxw 0) 1))
               (%ch-set-rx-wait-bit! tch)
               (%spin-unlock! lock)))
            (else
             (let ((lock (%ch-lock ch)))
               (%spin-lock! lock)
               (if (eq? kind 'recv)
                   (let ((rxw (%ch-rx-waiters ch)))
                     (%ch-sel-recv-waiters-set! ch (cons entry (%ch-sel-recv-waiters ch)))
                     (%fxatom-set-seq! rxw (fx+ (##vector-ref rxw 0) 1))
                     (%ch-set-rx-wait-bit! ch))
                   (let ((txw (%ch-tx-waiters ch)))
                     (%ch-sel-send-waiters-set! ch (cons entry (%ch-sel-send-waiters ch)))
                     (%fxatom-set-seq! txw (fx+ (##vector-ref txw 0) 1))
                     (%ch-set-tx-wait-bit! ch)))
               (%spin-unlock! lock))))
          (loop (cdr rs))))))

;; Remove `entry` from every channel in `regs` where it is still linked,
;; decrementing rx-waiters / tx-waiters or restoring oneshot EMPTY(0).
(define (%select-unregister-all! regs entry)
  (let loop ((rs regs))
    (if (pair? rs)
        (let* ((reg (car rs))
               (kind (car reg))
               (ch (cdr reg)))
          (cond
            ((fiber-unbounded-channel? ch)
             (let ((lock (%uch-rx-lock ch)))
               (%spin-lock! lock)
               (let rm ((cur (%uch-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%uch-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
                   (%uch-clear-rx-wait-bit! (%uch-state ch)))
               (%spin-unlock! lock)))
            ((fiber-oneshot? ch)
             (%oneshot-sel-unregister-c! ch entry))
            ((fiber-watch-receiver? ch)
             (let* ((w (%fwrx-watch ch))
                    (slock (%fwatch-sel-lock w))
                    (scnt (%fwatch-sel-cnt w)))
               (%spin-lock! slock)
               (let rm ((cur (%fwatch-sel-rx w)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%fwatch-sel-rx-set! w (cdr cur)))
                    (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1)))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! slock)))
            ((fiber-broadcast-receiver? ch)
             (let* ((bc (%fbcrx-bc ch))
                    (slock (%fbc-sel-lock bc))
                    (scnt (%fbc-sel-cnt bc)))
               (%spin-lock! slock)
               (let rm ((cur (%fbc-sel-rx bc)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%fbc-sel-rx-set! bc (cdr cur)))
                    (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1)))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! slock)))
            ((fiber-cancel-token? ch)
             (let ((lock (%fctok-lock ch)))
               (%spin-lock! lock)
               (let rm ((cur (%fctok-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%fctok-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! lock)))
            ((fiber-task? ch)
             (let ((lock (%ftask-lock ch)))
               (%spin-lock! lock)
               (let rm ((cur (%ftask-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%ftask-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! lock)))
            ((fiber-promise? ch)
             (let ((lock (%fprom-lock ch)))
               (%spin-lock! lock)
               (let rm ((cur (%fprom-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%fprom-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! lock)))
            ((fiber-latch? ch)
             (let ((lock (%flatch-lock ch)))
               (%spin-lock! lock)
               (let rm ((cur (%flatch-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%flatch-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! lock)))
            ((fiber-join-set? ch)
             (let ((lock (%fjs-lock ch)))
               (%spin-lock! lock)
               (let rm ((cur (%fjs-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%fjs-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! lock)))
            ((fiber-ticker? ch)
             (let* ((tch (%ftick-ch ch))
                    (lock (%ch-lock tch)))
               (%spin-lock! lock)
               (let rm ((cur (%ch-sel-recv-waiters tch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%ch-sel-recv-waiters-set! tch (cdr cur)))
                    (let ((rxw (%ch-rx-waiters tch)))
                      (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! lock)))
            (else
             (let ((lock (%ch-lock ch)))
               (%spin-lock! lock)
               (if (eq? kind 'recv)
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
                   (let rm ((cur (%ch-sel-send-waiters ch)) (prev #f))
                     (cond
                       ((null? cur) #!void)
                       ((eq? (car cur) entry)
                        (if prev
                            (set-cdr! prev (cdr cur))
                            (%ch-sel-send-waiters-set! ch (cdr cur)))
                        (let ((txw (%ch-tx-waiters ch)))
                          (%fxatom-set-seq! txw (fx- (##vector-ref txw 0) 1))))
                       (else (rm (cdr cur) cur)))))
               (%spin-unlock! lock))))
          (loop (cdr rs))))))

;; Direct single-channel 4-state Dekker timed park for fiber-recv-timeout!
;; and fiber-send-timeout! (zero ops-vec / regs-list / call-with-values overhead).
(define (%ch-single-unregister! ch send? entry)
  (let ((lock (%ch-lock ch)))
    (%spin-lock! lock)
    (if send?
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
        (let rm ((cur (%ch-sel-recv-waiters ch)) (prev #f))
          (cond
            ((null? cur) #!void)
            ((eq? (car cur) entry)
             (if prev
                 (set-cdr! prev (cdr cur))
                 (%ch-sel-recv-waiters-set! ch (cdr cur)))
             (let ((rxw (%ch-rx-waiters ch)))
               (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))))
            (else (rm (cdr cur) cur)))))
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
(define (%ch-unbuf-park-send-timeout-cont! raw-k ch info)
  (let* ((ctx (%current-wctx))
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

;; Unbuffered (cap == 0) direct timed recv park continuation:
;; entry = #(est fk %CH-EMPTY #f); on handoff returns payload, on close #!eof, on timeout %CH-EMPTY.
(define (%ch-unbuf-park-recv-timeout-cont! raw-k ch info)
  (let* ((ctx (%current-wctx))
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

(define (%ch-single-park-timeout-cont! raw-k ch info)
  (let* ((ctx (%current-wctx))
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

;; Multi-channel Dekker park continuation (4-state protocol):
;;   0 = REGISTERING  (registering across channels; wakers transition 0 -> 3 without waking fk)
;;   1 = PARKED       (all registrations complete; wakers CAS 1 -> 2 and call %wake-fk!)
;;   2 = CLAIMED      (fk woken exactly once)
;;   3 = EARLY_SIGNAL (signaled during registration; this fiber aborts & unregisters cleanly)
(define (%select-park-cont! raw-k regs entry timer-info)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (car entry))
         (deadline (and timer-info (car timer-info))))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (set-cdr! entry fk)
    (%select-register-all! regs entry)
    (if deadline
        (set-cdr! timer-info (%timer-schedule! (%wctx-sched ctx) deadline 'select entry)))
    (%seq-cst-fence!)
    (let rchk ((rs regs))
      (cond
        ((null? rs)
         (if (and deadline (>= (real-time) deadline))
             (begin
               (%fxatom-set-seq! state 3)
               (if (cdr timer-info)
                   (begin
                     (%timer-cancel! (cdr timer-info))
                     (set-cdr! timer-info #f)))
               (%select-unregister-all! regs entry)
               (%free-fk! ctx fk)
               (if tc (%set-tc! tc))
               (##continuation-return raw-k 'aborted))
             ;; Transition REGISTERING (0) -> PARKED (1). If a channel or timer
             ;; already set EARLY_SIGNAL (3) during registration, abort directly.
             (if (fx= (%fxatom-cas-seq! state 0 1) 0)
                 (%sched-switch-next! ctx)
                 (begin
                   (if (and timer-info (cdr timer-info))
                       (begin
                         (%timer-cancel! (cdr timer-info))
                         (set-cdr! timer-info #f)))
                   (%select-unregister-all! regs entry)
                   (%free-fk! ctx fk)
                   (if tc (%set-tc! tc))
                   (##continuation-return raw-k 'aborted)))))
        ((%select-reg-ready? (caar rs) (cdar rs))
         ;; Still in REGISTERING (0) or EARLY_SIGNAL (3) — no waker can call %wake-fk!
         (%fxatom-set-seq! state 3)
         (if (and timer-info (cdr timer-info))
             (begin
               (%timer-cancel! (cdr timer-info))
               (set-cdr! timer-info #f)))
         (%select-unregister-all! regs entry)
         (%free-fk! ctx fk)
         (if tc (%set-tc! tc))
         (##continuation-return raw-k 'aborted))
        (else
         (rchk (cdr rs)))))))

;; Fair rotating non-blocking poll across ops vector of length n (0 <= start < n).
;; Uses increment-and-wrap instead of hardware division.
;; Returns (values idx val) on hit, or (values -1 %SEL-EMPTY) if none ready.
(define (%select-try-poll! ops-vec n start)
  (let ((last (fx- n 1)))
    (let loop ((step 0) (idx start))
      (if (fx= step n)
          (values -1 %SEL-EMPTY)
          (let* ((op (vector-ref ops-vec idx))
                 (kind (car op))
                 (next-idx (if (fx= idx last) 0 (fx+ idx 1))))
            (if (eq? kind 'recv)
                (let* ((ch (cdr op))
                       (v (%select-try-recv! ch %SEL-EMPTY)))
                  (if (not (eq? v %SEL-EMPTY))
                      (values idx v)
                      (loop (fx+ step 1) next-idx)))
                (let* ((ch (cadr op))
                       (val (caddr op)))
                  (if (fiber-try-send! ch val)
                      (values idx #t)
                      (loop (fx+ step 1) next-idx)))))))))

;; Build deduplicated (kind . ch) registration list lazily (only when parking).
(define (%select-build-regs ops-vec n)
  (let loop ((i 0) (regs '()))
    (if (fx= i n)
        regs
        (let* ((op (vector-ref ops-vec i))
               (kind (car op))
               (ch (if (eq? kind 'recv) (cdr op) (cadr op))))
          (let dup ((rs regs))
            (cond
              ((null? rs) (loop (fx+ i 1) (cons (cons kind ch) regs)))
              ((and (eq? (caar rs) kind) (eq? (cdar rs) ch)) (loop (fx+ i 1) regs))
              (else (dup (cdr rs)))))))))

;; Procedural multi-channel select:
;;   ops: list of `(cons 'recv ch)` or `(list 'send ch val)`
;;   default-thunk (optional): invoked when no op is immediately ready
;;   timeout-secs (optional): non-negative real timeout in seconds
;;   timeout-thunk (optional): invoked when timeout expires (defaults to (values -2 #f))
;; Returns `(values idx val)` for the winning op (or default/timeout thunk result).
(define (fiber-select-ops ops
                          #!optional
                          (default-thunk #f)
                          (timeout-secs #f)
                          (timeout-thunk #f))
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
      ;; Validate ops and build compact vector (regs built lazily only on park)
      (let* ((n (length ops))
             (ops-vec (make-vector n #f)))
        (let vloop ((xs ops) (i 0))
          (if (pair? xs)
              (let ((op (car xs)))
                (if (not (pair? op))
                    (error "fiber-select-ops: invalid op descriptor" op))
                (let ((kind (car op)))
                  (cond
                    ((eq? kind 'recv)
                     (let ((ch (cdr op)))
                       (if (and (not (fiber-channel? ch))
                                (not (fiber-unbounded-channel? ch))
                                (not (fiber-oneshot? ch))
                                (not (fiber-watch-receiver? ch))
                                (not (fiber-broadcast-receiver? ch))
                                (not (fiber-cancel-token? ch))
                                (not (fiber-task? ch))
                                (not (fiber-promise? ch))
                                (not (fiber-latch? ch))
                                (not (fiber-join-set? ch))
                                (not (fiber-ticker? ch)))
                           (error "fiber-select-ops: recv op expected selectable endpoint" ch))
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
        (let ((start (%select-fast-start n)))
          ;; Fast path: single non-blocking poll pass (zero regs/timer/park allocation)
          (call-with-values
           (lambda () (%select-try-poll! ops-vec n start))
           (lambda (idx val)
             (if (fx>= idx 0)
                 (values idx val)
                 (cond
                   (default-thunk
                    (default-thunk))
                   ((and timeout-secs (<= timeout-secs 0))
                    (if timeout-thunk (timeout-thunk) (values -2 #f)))
                   (else
                    ;; Blocking path: lazily build deduplicated regs and park across channels
                    (let ((regs (%select-build-regs ops-vec n))
                          (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
                      (let ploop ((round 1) (aborts 0))
                        (let ((rstart (fxremainder (fx+ start round) n)))
                          (if (%worker-ctx? (%carrier-wctx))
                              (let* ((entry (cons (%make-fxatom 0) #f))
                                     (timer-info (if deadline (cons deadline #f) #f))
                                     (res (##continuation-capture %select-park-cont! regs entry timer-info)))
                                (if (and timer-info (cdr timer-info))
                                    (begin
                                      (%timer-cancel! (cdr timer-info))
                                      (set-cdr! timer-info #f)))
                                (if (not (eq? res 'aborted))
                                    (%select-unregister-all! regs entry))
                                (call-with-values
                                 (lambda () (%select-try-poll! ops-vec n rstart))
                                 (lambda (idx2 val2)
                                   (cond
                                     ((fx>= idx2 0) (values idx2 val2))
                                     ((and deadline (>= (real-time) deadline))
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
                                 (lambda () (%select-try-poll! ops-vec n rstart))
                                 (lambda (idx2 val2)
                                   (cond
                                     ((fx>= idx2 0) (values idx2 val2))
                                     ((and deadline (>= (real-time) deadline))
                                      (if timeout-thunk (timeout-thunk) (values -2 #f)))
                                     (else
                                      (ploop (fx+ round 1) 0)))))))))))))))))))

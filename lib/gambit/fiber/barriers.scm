;;;============================================================================

;;; File: "barriers.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fiber Barrier, Condvar, Once & Countdown Latch

;;;----------------------------------------------------------------------------
;;; Reusable Multi-Generation Fiber Barrier (Leader Zero-Capture Fast Path)

(define-type fiber-barrier
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000B
  constructor: %make-fiber-barrier
  predicate: fiber-barrier?
  (parties   %fbar-parties)                      ;; fixnum >= 1
  (remaining %fbar-remaining)                    ;; fxatom 1..parties
  (gen       %fbar-gen)                          ;; 128B-padded fxatom generation
  (lock      %fbar-lock)                         ;; fxatom spinlock
  (wait-q    %fbar-wait-q)                       ;; intrusive %wait-q
  (timed-q   %fbar-timed-q %fbar-timed-q-set!))  ;; list of timed-waiter entries

(define (make-fiber-barrier parties)
  (if (or (not (fixnum? parties)) (fx< parties 1))
      (error "make-fiber-barrier: expected positive fixnum parties" parties))
  (%make-fiber-barrier
   parties
   (%make-fxatom parties)
   (%make-padded-fxatom 0)
   (%make-fxatom 0)
   (%make-wait-q #f #f)
   '()))

(define (fiber-barrier-parties bar)
  (if (not (fiber-barrier? bar))
      (error "fiber-barrier-parties: expected fiber-barrier" bar))
  (%fbar-parties bar))

(define (fiber-barrier-generation bar)
  (if (not (fiber-barrier? bar))
      (error "fiber-barrier-generation: expected fiber-barrier" bar))
  (%fxatom-load-acq (%fbar-gen bar)))

;; Must be called under `(%fbar-lock bar)` when `remaining == 1`.
;; Resets `remaining = parties`, bumps `gen`, drains `wait-q` and atomically
;; claims every live entry in `timed-q`. Returns list of %fiber-k to wake.
(define (%bar-complete-locked! bar)
  (let ((rem-box (%fbar-remaining bar))
        (gen (%fbar-gen bar))
        (wq (%fbar-wait-q bar))
        (woken '()))
    (%fxatom-set-rel! rem-box (%fbar-parties bar))
    (%fxatom-set-seq! gen (fx+ (##vector-ref gen 0) 1))
    (let drain ()
      (if (not (%wq-empty? wq))
          (begin
            (set! woken (cons (%wq-pop! wq) woken))
            (drain))))
    (let ((tq (%fbar-timed-q bar)))
      (if (pair? tq)
          (begin
            (%fbar-timed-q-set! bar '())
            (let claim ((ts tq))
              (if (pair? ts)
                  (let ((c (%timed-entry-claim! (car ts))))
                    (if (%fiber-k? c)
                        (set! woken (cons c woken)))
                    (claim (cdr ts))))))))
    woken))

;; Leaf-lock timer callback for `fiber-barrier-wait-timeout!`:
;; Unlinks `entry` and refunds `remaining += 1` strictly iff `entry` is still
;; linked in `timed-q` (guaranteeing exact participant conservation and zero
;; double-refund across arbitrary concurrent timed waiters).
(define (%bar-timeout-entry! payload)
  (let* ((bar (car payload))
         (entry (cdr payload))
         (lock (%fbar-lock bar))
         (wake-fk #f))
    (%spin-lock! lock)
    (let ((found? #f))
      (let lp ((cur (%fbar-timed-q bar)) (prev #f))
        (cond
          ((null? cur) #!void)
          ((eq? (car cur) entry)
           (set! found? #t)
           (if prev
               (set-cdr! prev (cdr cur))
               (%fbar-timed-q-set! bar (cdr cur))))
          (else (lp (cdr cur) cur))))
      (if found?
          (let ((rem-box (%fbar-remaining bar))
                (est (vector-ref entry 0)))
            (%fxatom-set-rel! rem-box (fx+ (%fxatom-load-rlx rem-box) 1))
            (let clp ()
              (let ((s (%fxatom-load-acq est)))
                (cond
                  ((fx= s 1)
                   (if (fx= (%fxatom-cas-seq! est 1 4) 1)
                       (set! wake-fk (vector-ref entry 1))
                       (clp)))
                  ((fx= s 0)
                   (if (not (fx= (%fxatom-cas-seq! est 0 4) 0))
                       (clp)))
                  (else #!void)))))))
    (%spin-unlock! lock)
    (if (%fiber-k? wake-fk)
        (begin
          (%fk-val-set! wake-fk (vector-ref entry 2))
          (%wake-fk! wake-fk)))))

(define (%bar-park-on-sched! ctx raw-k bar)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%fbar-lock bar))
         (rem-box (%fbar-remaining bar))
         (wq (%fbar-wait-q bar)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (let ((rem (%fxatom-load-rlx rem-box)))
      (if (fx= rem 1)
          (let ((woken (%bar-complete-locked! bar)))
            (%spin-unlock! lock)
            (let wake ((ws woken))
              (if (pair? ws)
                  (let ((wfk (car ws)))
                    (%fk-val-set! wfk #f)
                    (%wake-fk! wfk)
                    (wake (cdr ws)))))
            (%free-fk! ctx fk)
            (if tc (%set-tc! tc))
            (%return-oneshot! raw-k #t))
          (begin
            (%fxatom-set-rel! rem-box (fx- rem 1))
            (%wq-push! wq fk)
            (%spin-unlock! lock)
            (%sched-switch-next! ctx))))))

;; Generation-aware SMP idle spin arrival for `fiber-barrier-wait!`:
;; only engages when `num_workers > 1` and current worker `lifo`/`dq` are empty.
;; Acquires `bar.lock`:
;;   - if `remaining == 1`: unlocks and returns `-1` (caller runs leader completion)
;;   - if `remaining > 1`: decrements `remaining` once, unlocks, spins on `gen != my_gen`
;;     (bailing immediately if local work arrives):
;;     * if `gen` advances during spin -> returns `-3` (follower done, zero capture!)
;;     * if spin expires while `gen == my_gen` -> returns `my_gen >= 0` (caller parks
;;       via `%bar-park-gen-cont!` WITHOUT decrementing `remaining` again)
;; Returns `-2` immediately if worker is single-core or has local runnable work.
(define (%bar-arrive-spin-c! bar ctx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
     ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
     ___WORD ___out = -2;
     if (___INT(___sch_f[1]) > 1 && ___ctx_f[6] == ___FAL) {
       ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
       ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
       ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
       if (___INT(___atomic_word_load(___dt_p, 0)) <= ___INT(___atomic_word_load(___dh_p, 0))) {
         ___WORD *___bf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
         ___VOLATILE ___WORD *___rem_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[2], ___tVECTOR));
         ___VOLATILE ___WORD *___gen_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[3], ___tVECTOR));
         ___VOLATILE ___WORD *___lp    = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[4], ___tVECTOR));
         /* Bounded try-lock so C code can never block a Gambit GC safepoint
            held by a Scheme caller allocating under bar.lock. */
         int ___got_lock = 0;
         int ___lt;
         for (___lt = 0; ___lt < 32; ___lt++) {
           if (___atomic_word_load(___lp, 0) == ___FIX(0)) {
             if (___atomic_word_cas(___lp, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
               ___got_lock = 1;
               break;
             }
           }
#if defined(__aarch64__)
           __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
           __asm__ __volatile__(\"pause\");
#endif
         }
         if (___got_lock) {
           ___WORD ___rem = ___INT(___atomic_word_load(___rem_p, 0));
           if (___rem == 1) {
             ___atomic_word_store(___lp, ___FIX(0), 2);
             ___out = -1;
           } else {
             ___WORD ___my_gen = ___INT(___atomic_word_load(___gen_p, 0));
             ___atomic_word_store(___rem_p, ___FIX(___rem - 1), 2);
             ___atomic_word_store(___lp, ___FIX(0), 2);
             ___out = ___my_gen;
             int ___sp;
             for (___sp = 0; ___sp < 128; ___sp++) {
               if (___INT(___atomic_word_load(___gen_p, 1)) != ___my_gen) {
                 ___out = -3;
                 break;
               }
               ___WORD ___pmax = (___sp < 4) ? (((___WORD)1) << ___sp) : 16;
               ___WORD ___p;
               for (___p = 0; ___p < ___pmax; ___p++) {
#if defined(__aarch64__)
                 __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
                 __asm__ __volatile__(\"pause\");
#endif
               }
               if (___ctx_f[6] != ___FAL ||
                   ___INT(___atomic_word_load(___dt_p, 0)) > ___INT(___atomic_word_load(___dh_p, 0))) {
                 if (___INT(___atomic_word_load(___gen_p, 1)) != ___my_gen) {
                   ___out = -3;
                 }
                 break;
               }
             }
           }
         }
       }
     }
     ___RESULT = ___FIX(___out);"
    bar ctx)
   -2))

;; Bail-to-park helper for a follower that already decremented `remaining` in
;; `my-gen` via `%bar-arrive-spin-c!`: checks `gen == my-gen` under `bar.lock`
;; and parks into `wait-q` WITHOUT decrementing `remaining` a second time.
(define (%bar-park-gen-on-sched! ctx raw-k args)
  (let* ((bar (car args))
         (my-gen (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%fbar-lock bar))
         (gen (%fbar-gen bar))
         (wq (%fbar-wait-q bar))
         (parked? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (if (fx= (%fxatom-load-rlx gen) my-gen)
        (begin
          (%wq-push! wq fk)
          (set! parked? #t)))
    (%spin-unlock! lock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #f)))))

(define (%bar-park-gen-cont! raw-k bar my-gen)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %bar-park-gen-on-sched! ctx raw-k (cons bar my-gen))))

(define (%bar-park-cont! raw-k bar)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %bar-park-on-sched! ctx raw-k bar)))

(define (%bar-park-timeout-on-sched! ctx raw-k args)
  (let* ((bar (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%fbar-lock bar))
         (rem-box (%fbar-remaining bar))
         (leader? #f)
         (woken '()))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (let ((rem (%fxatom-load-rlx rem-box)))
      (if (fx= rem 1)
          (begin
            (set! leader? #t)
            (set! woken (%bar-complete-locked! bar)))
          (begin
            (%fxatom-set-rel! rem-box (fx- rem 1))
            (%fbar-timed-q-set! bar (cons entry (%fbar-timed-q bar))))))
    (%spin-unlock! lock)
    (if leader?
        (begin
          (let wake ((ws woken))
            (if (pair? ws)
                (let ((wfk (car ws)))
                  (%fk-val-set! wfk #f)
                  (%wake-fk! wfk)
                  (wake (cdr ws)))))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #t))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'barrier-timeout (cons bar entry))))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (if (fx= prev 3) #f 'timeout)))))))))

(define (%bar-park-timeout-cont! raw-k bar info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %bar-park-timeout-on-sched! ctx raw-k (cons bar info))))

(define (fiber-barrier-wait! bar)
  (if (not (fiber-barrier? bar))
      (error "fiber-barrier-wait!: expected fiber-barrier" bar))
  (cond
    ((fx= (%fbar-parties bar) 1)
     (%fxatom-add-acqrel! (%fbar-gen bar) 1)
     #t)
    ((%worker-ctx? (%carrier-wctx))
     ;; Leader zero-capture fast path & generation-aware SMP idle spin arrival:
     (let ((rem-box (%fbar-remaining bar))
           (w (%carrier-wctx)))
       (let ((spin-rc (if (fx= (%fxatom-load-acq rem-box) 1)
                          -1
                          (%bar-arrive-spin-c! bar w))))
         (cond
           ((fx= spin-rc -3) #f)
           ((fx= spin-rc -1)
            (let ((lock (%fbar-lock bar))
                  (leader? #f)
                  (woken '()))
              (%spin-lock! lock)
              (if (fx= (%fxatom-load-rlx rem-box) 1)
                  (begin
                    (set! leader? #t)
                    (set! woken (%bar-complete-locked! bar))))
              (%spin-unlock! lock)
              (if leader?
                  (begin
                    (let wake ((ws woken))
                      (if (pair? ws)
                          (let ((wfk (car ws)))
                            (%fk-val-set! wfk #f)
                            (%wake-fk! wfk)
                            (wake (cdr ws)))))
                    #t)
                  (##continuation-capture %bar-park-cont! bar))))
           ((fx>= spin-rc 0)
            (##continuation-capture %bar-park-gen-cont! bar spin-rc))
           (else
            (##continuation-capture %bar-park-cont! bar))))))
    (else
     (let ((lock (%fbar-lock bar))
           (rem-box (%fbar-remaining bar))
           (gen (%fbar-gen bar))
           (leader? #f)
           (my-gen 0)
           (woken '()))
       (%spin-lock! lock)
       (set! my-gen (%fxatom-load-rlx gen))
       (let ((rem (%fxatom-load-rlx rem-box)))
         (if (fx= rem 1)
             (begin
               (set! leader? #t)
               (set! woken (%bar-complete-locked! bar)))
             (%fxatom-set-rel! rem-box (fx- rem 1))))
       (%spin-unlock! lock)
       (if leader?
           (begin
             (let wake ((ws woken))
               (if (pair? ws)
                   (let ((wfk (car ws)))
                     (%fk-val-set! wfk #f)
                     (%wake-fk! wfk)
                     (wake (cdr ws)))))
             #t)
           (let spin ()
             (thread-yield!)
             (if (fx= (%fxatom-load-acq gen) my-gen)
                 (spin)
                 #f)))))))

;; Generation-safe timed barrier wait: returns #t (leader), #f (follower), or
;; `timeout-val` (default 'timeout, unambiguous with #t/#f) if `timeout-secs`
;; expires before `parties` live participants arrive, safely refunding the slot.
(define (fiber-barrier-wait-timeout! bar timeout-secs #!optional (timeout-val 'timeout))
  (if (not (fiber-barrier? bar))
      (error "fiber-barrier-wait-timeout!: expected fiber-barrier" bar))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-barrier-wait-timeout!: expected non-negative real timeout" timeout-secs))
  (cond
    ((fx= (%fbar-parties bar) 1)
     (%fxatom-add-acqrel! (%fbar-gen bar) 1)
     #t)
    ((= timeout-secs 0)
     ;; Leader zero-capture check: succeeds immediately iff remaining == 1!
     (let ((rem-box (%fbar-remaining bar))
           (lock (%fbar-lock bar))
           (leader? #f)
           (woken '()))
       (if (fx= (%fxatom-load-acq rem-box) 1)
           (begin
             (%spin-lock! lock)
             (if (fx= (%fxatom-load-rlx rem-box) 1)
                 (begin
                   (set! leader? #t)
                   (set! woken (%bar-complete-locked! bar))))
             (%spin-unlock! lock)))
       (if leader?
           (begin
             (let wake ((ws woken))
               (if (pair? ws)
                   (let ((wfk (car ws)))
                     (%fk-val-set! wfk #f)
                     (%wake-fk! wfk)
                     (wake (cdr ws)))))
             #t)
           timeout-val)))
    ((%worker-ctx? (%carrier-wctx))
     (let ((rem-box (%fbar-remaining bar)))
       (if (fx= (%fxatom-load-acq rem-box) 1)
           (let ((lock (%fbar-lock bar))
                 (leader? #f)
                 (woken '()))
             (%spin-lock! lock)
             (if (fx= (%fxatom-load-rlx rem-box) 1)
                 (begin
                   (set! leader? #t)
                   (set! woken (%bar-complete-locked! bar))))
             (%spin-unlock! lock)
             (if leader?
                 (begin
                   (let wake ((ws woken))
                     (if (pair? ws)
                         (let ((wfk (car ws)))
                           (%fk-val-set! wfk #f)
                           (%wake-fk! wfk)
                           (wake (cdr ws)))))
                   #t)
                 (let* ((entry (vector (%make-fxatom 0) #f 'timeout))
                        (tbox (cons #f #f))
                        (info (vector entry (+ (real-time) timeout-secs) tbox))
                        (res (##continuation-capture %bar-park-timeout-cont! bar info)))
                   (if (car tbox)
                       (begin
                         (%timer-cancel! (car tbox))
                         (set-car! tbox #f)))
                   (if (eq? res 'timeout) timeout-val res))))
           (let* ((entry (vector (%make-fxatom 0) #f 'timeout))
                  (tbox (cons #f #f))
                  (info (vector entry (+ (real-time) timeout-secs) tbox))
                  (res (##continuation-capture %bar-park-timeout-cont! bar info)))
             (if (car tbox)
                 (begin
                   (%timer-cancel! (car tbox))
                   (set-car! tbox #f)))
             (if (eq? res 'timeout) timeout-val res)))))
    (else
     ;; Host OS thread fallback: registers sentinel entry in timed-q
     (let ((lock (%fbar-lock bar))
           (rem-box (%fbar-remaining bar))
           (entry (vector (%make-fxatom 1) #f 'timeout))
           (leader? #f)
           (woken '()))
       (%spin-lock! lock)
       (let ((rem (%fxatom-load-rlx rem-box)))
         (if (fx= rem 1)
             (begin
               (set! leader? #t)
               (set! woken (%bar-complete-locked! bar)))
             (begin
               (%fxatom-set-rel! rem-box (fx- rem 1))
               (%fbar-timed-q-set! bar (cons entry (%fbar-timed-q bar))))))
       (%spin-unlock! lock)
       (if leader?
           (begin
             (let wake ((ws woken))
               (if (pair? ws)
                   (let ((wfk (car ws)))
                     (%fk-val-set! wfk #f)
                     (%wake-fk! wfk)
                     (wake (cdr ws)))))
             #t)
           (let ((est (vector-ref entry 0))
                 (deadline (+ (real-time) timeout-secs)))
             (let spin ()
               (let ((s (%fxatom-load-acq est)))
                 (cond
                   ((fx= s 2) #f)
                   ((>= (real-time) deadline)
                    (%bar-timeout-entry! (cons bar entry))
                    (if (fx= (%fxatom-load-acq est) 4) timeout-val #f))
                   (else
                    (thread-yield!)
                    (spin)))))))))))

;;;----------------------------------------------------------------------------
;;; Fiber Condition Variable (5-State Unlock-Before-Park + Optional Timeout)
;;;
;;; Entry layout: (state-fxatom . fk)
;;;   0 = REGISTERING   (enqueued on cv before mutex unlock)
;;;   1 = PARKED        (fiber parked; signal or timeout wins CAS 1 -> 2)
;;;   2 = CLAIMED       (fk woken at most once; fk.val = #t signal, #f timeout)
;;;   3 = EARLY_SIGNAL  (signaled before park completed -> return #t)
;;;   4 = EARLY_TIMEOUT (timed out before park completed -> return #f)

(define-type fiber-condvar
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000D
  constructor: %make-fiber-condvar
  predicate: fiber-condvar?
  (lock %fcv-lock)
  (head %fcv-head %fcv-head-set!)
  (tail %fcv-tail %fcv-tail-set!))

(define (make-fiber-condvar)
  (%make-fiber-condvar (%make-fxatom 0) #f #f))

(define (%cv-enqueue! cv entry)
  (let ((lock (%fcv-lock cv))
        (cell (cons entry #f)))
    (%spin-lock! lock)
    (let ((t (%fcv-tail cv)))
      (if t
          (set-cdr! t cell)
          (%fcv-head-set! cv cell))
      (%fcv-tail-set! cv cell))
    (%spin-unlock! lock)))

(define (%cv-unlink! cv entry)
  (let ((lock (%fcv-lock cv)))
    (%spin-lock! lock)
    (let lp ((cur (%fcv-head cv)) (prev #f))
      (cond
        ((not cur) #!void)
        ((eq? (car cur) entry)
         (let ((nxt (cdr cur)))
           (if prev
               (set-cdr! prev nxt)
               (%fcv-head-set! cv nxt))
           (if (not nxt)
               (%fcv-tail-set! cv prev))))
        (else (lp (cdr cur) cur))))
    (%spin-unlock! lock)))

(define (%cv-signal-entry! entry)
  (let ((state (car entry)))
    (let loop ()
      (let ((s (%fxatom-load-seq state)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! state 1 2) 1)
               (let ((fk (cdr entry)))
                 (%fk-val-set! fk #t)
                 (%wake-fk! fk)
                 #t)
               (loop)))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! state 0 3) 0)
               #t
               (loop)))
          (else #f))))))

(define (%cv-timeout-entry! entry)
  (let ((state (car entry)))
    (let loop ()
      (let ((s (%fxatom-load-seq state)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! state 1 2) 1)
               (let ((fk (cdr entry)))
                 (%fk-val-set! fk #f)
                 (%wake-fk! fk)
                 #t)
               (loop)))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! state 0 4) 0)
               #t
               (loop)))
          (else #f))))))

(define (%cv-wait-park-on-sched! ctx raw-k args)
  (let* ((cv (vector-ref args 0))
         (mtx (vector-ref args 1))
         (info (vector-ref args 2))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (car info))
         (timer-info (cdr info))
         (state (car entry))
         (deadline (and timer-info (car timer-info))))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (set-cdr! entry fk)
    ;; Enqueue entry (state=0) BEFORE unlocking mutex so no signal can be lost.
    (%cv-enqueue! cv entry)
    (%fmtx-unlock-fast! mtx)
    (if deadline
        (set-cdr! timer-info (%timer-schedule! (%wctx-sched ctx) deadline 'cv-timeout entry)))
    (let ((prev (%fxatom-cas-seq! state 0 1)))
      (if (fx= prev 0)
          (%sched-switch-next! ctx)
          (begin
            (if (and timer-info (cdr timer-info))
                (begin
                  (%timer-cancel! (cdr timer-info))
                  (set-cdr! timer-info #f)))
            (%cv-unlink! cv entry)
            (%free-fk! ctx fk)
            (if tc (%set-tc! tc))
            (%return-oneshot! raw-k (fx= prev 3)))))))

(define (%cv-wait-park-cont! raw-k cv mtx info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %cv-wait-park-on-sched! ctx raw-k (vector cv mtx info))))

;; Atomically release `mtx`, park on `cv` until signaled/broadcast (or optional
;; relative `timeout-secs` expires), and re-acquire `mtx` before returning.
;; Returns #t if woken by signal/broadcast, #f if timed out.
(define (fiber-condvar-wait! cv mtx #!optional (timeout-secs #f))
  (if (not (fiber-condvar? cv))
      (error "fiber-condvar-wait!: expected fiber-condvar" cv))
  (if (not (fiber-mutex? mtx))
      (error "fiber-condvar-wait!: expected fiber-mutex" mtx))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-condvar-wait!: expected non-negative real timeout or #f" timeout-secs))
  (if (fx= (%fxatom-load-acq (%fmtx-locked mtx)) 0)
      (error "fiber-condvar-wait!: mutex not locked" mtx))
  (cond
    ((and timeout-secs (= timeout-secs 0))
     (fiber-mutex-unlock! mtx)
     (if (%worker-ctx? (%carrier-wctx)) (fiber-yield) (thread-yield!))
     (fiber-mutex-lock! mtx)
     #f)
    ((%worker-ctx? (%carrier-wctx))
     (let* ((entry (cons (%make-fxatom 0) #f))
            (timer-info (if timeout-secs (cons (+ (real-time) timeout-secs) #f) #f))
            (info (cons entry timer-info))
            (signaled? (##continuation-capture %cv-wait-park-cont! cv mtx info)))
       (if (and timer-info (cdr timer-info))
           (begin
             (%timer-cancel! (cdr timer-info))
             (set-cdr! timer-info #f)))
       (if (not signaled?)
           (%cv-unlink! cv entry))
       (%fmtx-lock-fast! mtx)
       signaled?))
    (else
     (let* ((state (%make-fxatom 0))
            (entry (cons state #f))
            (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
       (%cv-enqueue! cv entry)
       (fiber-mutex-unlock! mtx)
       (let spin ()
         (let ((s (%fxatom-load-acq state)))
           (cond
             ((fx= s 3)
              (fiber-mutex-lock! mtx)
              #t)
             ((and deadline (>= (real-time) deadline))
              (let ((prev (%fxatom-cas-seq! state 0 4)))
                (%cv-unlink! cv entry)
                (fiber-mutex-lock! mtx)
                (fx= prev 3)))
             (else
              (thread-yield!)
              (spin)))))))))

(define (fiber-condvar-signal! cv)
  (if (not (fiber-condvar? cv))
      (error "fiber-condvar-signal!: expected fiber-condvar" cv))
  (let ((lock (%fcv-lock cv)))
    (let loop ()
      (let ((entry #f))
        (%spin-lock! lock)
        (let ((h (%fcv-head cv)))
          (if h
              (let ((nxt (cdr h)))
                (set! entry (car h))
                (%fcv-head-set! cv nxt)
                (if (not nxt) (%fcv-tail-set! cv #f)))))
        (%spin-unlock! lock)
        (if entry
            (if (not (%cv-signal-entry! entry))
                (loop))))))
  #!void)

(define (fiber-condvar-broadcast! cv)
  (if (not (fiber-condvar? cv))
      (error "fiber-condvar-broadcast!: expected fiber-condvar" cv))
  (let ((lock (%fcv-lock cv))
        (all #f))
    (%spin-lock! lock)
    (set! all (%fcv-head cv))
    (%fcv-head-set! cv #f)
    (%fcv-tail-set! cv #f)
    (%spin-unlock! lock)
    (let wake ((cur all))
      (if cur
          (begin
            (%cv-signal-entry! (car cur))
            (wake (cdr cur))))))
  #!void)

;;;----------------------------------------------------------------------------
;;; Poison-Free Waiter-Bit Single-Initialization Cell (fiber-once)
;;;
;;; Single-word 4-state encoding in `state` (128B-padded atomic fixnum):
;;;   0 = UNINIT, 1 = RUNNING (no waiters), 2 = DONE, 3 = RUNNING_WAITERS
;;; Uncontended commit CAS(1 -> 2) and poison-free rollback CAS(1 -> 0) bypass
;;; `once.lock` completely; contended transitions from state 3 store the target
;;; state and wake all parked waiters under `once.lock`.

(define-type fiber-once
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000F
  constructor: %make-fiber-once
  predicate: fiber-once?
  (state   %fonce-state)
  (val     %fonce-val     %fonce-val-set!)
  (lock    %fonce-lock)
  (wait-q  %fonce-wait-q)
  (timed-q %fonce-timed-q %fonce-timed-q-set!))

(define (make-fiber-once)
  (%make-fiber-once
   (%make-padded-fxatom 0)
   #f
   (%make-fxatom 0)
   (%make-wait-q #f #f)
   '()))

(define (fiber-once-done? once)
  (if (not (fiber-once? once))
      (error "fiber-once-done?: expected fiber-once" once))
  (fx= (%fxatom-load-acq (%fonce-state once)) 2))

(define (fiber-once-try-get once #!optional (default #f))
  (if (not (fiber-once? once))
      (error "fiber-once-try-get: expected fiber-once" once))
  (if (fx= (%fxatom-load-acq (%fonce-state once)) 2)
      (%fonce-val once)
      default))

;; Uncontended release CAS(1 -> 2): returns #t when zero waiters were parked.
(define (%fonce-commit-fast-c! once)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___RESULT = (___atomic_word_cas(___p, ___FIX(1), ___FIX(2), 2) == ___FIX(1))
                 ? ___TRU : ___FAL;"
    once)
   (fx= (%fxatom-cas-seq! (%fonce-state once) 1 2) 1)))

;; Uncontended release CAS(1 -> 0): returns #t when zero waiters were parked.
(define (%fonce-rollback-fast-c! once)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___RESULT = (___atomic_word_cas(___p, ___FIX(1), ___FIX(0), 2) == ___FIX(1))
                 ? ___TRU : ___FAL;"
    once)
   (fx= (%fxatom-cas-seq! (%fonce-state once) 1 0) 1)))

(define (%once-finish-contended! once new-state wake-val)
  (let ((state (%fonce-state once))
        (lock (%fonce-lock once))
        (wq (%fonce-wait-q once))
        (woken '())
        (twoken '()))
    (%spin-lock! lock)
    (%fxatom-set-seq! state new-state)
    (let drain ()
      (if (not (%wq-empty? wq))
          (begin
            (set! woken (cons (%wq-pop! wq) woken))
            (drain))))
    (set! twoken (%fonce-timed-q once))
    (if (pair? twoken)
        (%fonce-timed-q-set! once '()))
    (%spin-unlock! lock)
    (let wake ((ws woken))
      (if (pair? ws)
          (let ((fk (car ws)))
            (%fk-val-set! fk wake-val)
            (%wake-fk! fk)
            (wake (cdr ws)))))
    (let twake ((ts twoken))
      (if (pair? ts)
          (let ((c (%timed-entry-claim! (car ts))))
            (if (%fiber-k? c)
                (begin
                  (%fk-val-set! c 'retry)
                  (%wake-fk! c)))
            (twake (cdr ts)))))))

(define (%once-unlink-timed! once entry)
  (let ((lock (%fonce-lock once)))
    (%spin-lock! lock)
    (let lp ((cur (%fonce-timed-q once)) (prev #f))
      (cond
        ((null? cur) #!void)
        ((eq? (car cur) entry)
         (if prev
             (set-cdr! prev (cdr cur))
             (%fonce-timed-q-set! once (cdr cur))))
        (else (lp (cdr cur) cur))))
    (%spin-unlock! lock)))

(define (%once-park-timeout-on-sched! ctx raw-k args)
  (let* ((once (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (state (%fonce-state once))
         (lock (%fonce-lock once))
         (park? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! state 1 3) 1)
               (set! park? #t)
               (loop)))
          ((fx= s 3)
           (set! park? #t))
          (else #!void))))
    (if park?
        (%fonce-timed-q-set! once (cons entry (%fonce-timed-q once))))
    (%spin-unlock! lock)
    (if (not park?)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k 'retry))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (%once-unlink-timed! once entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (if (fx= prev 3) 'retry 'timeout)))))))))

(define (%once-park-timeout-cont! raw-k once info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %once-park-timeout-on-sched! ctx raw-k (cons once info))))

(define (%once-park-on-sched! ctx raw-k once)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (%fonce-state once))
         (lock (%fonce-lock once))
         (wq (%fonce-wait-q once))
         (park? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! state 1 3) 1)
               (set! park? #t)
               (loop)))
          ((fx= s 3)
           (set! park? #t))
          (else #!void))))
    (if park?
        (begin
          (%wq-push! wq fk)
          (%spin-unlock! lock)
          (%sched-switch-next! ctx))
        (begin
          (%spin-unlock! lock)
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k 'retry)))))

(define (%once-park-cont! raw-k once)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %once-park-on-sched! ctx raw-k once)))

(define (fiber-once-call! once thunk)
  (if (not (fiber-once? once))
      (error "fiber-once-call!: expected fiber-once" once))
  (if (not (procedure? thunk))
      (error "fiber-once-call!: expected procedure" thunk))
  (let ((state (%fonce-state once)))
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((fx= s 2)
           (%fonce-val once))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-acq! state 0 1) 0)
               (let ((committed? #f)
                     (res #f))
                 (with-finally
                  (lambda ()
                    (set! res (thunk))
                    (%fonce-val-set! once res)
                    (set! committed? #t)
                    (if (not (%fonce-commit-fast-c! once))
                        (%once-finish-contended! once 2 #t))
                    res)
                  (lambda ()
                    (if (not committed?)
                        (if (not (%fonce-rollback-fast-c! once))
                            (%once-finish-contended! once 0 #f))))))
               (loop)))
          (else
           (if (%worker-ctx? (%carrier-wctx))
               (##continuation-capture %once-park-cont! once)
               (thread-yield!))
           (loop)))))))

;; Timed poison-free single initialization: returns the committed value
;; immediately if DONE, runs `thunk` directly if UNINIT, or waits up to
;; `timeout-secs` for an in-progress initializer (sharing a single monotonic
;; deadline across rollback retries) before returning `timeout-val`.
(define (fiber-once-call-timeout! once thunk timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-once? once))
      (error "fiber-once-call-timeout!: expected fiber-once" once))
  (if (not (procedure? thunk))
      (error "fiber-once-call-timeout!: expected procedure" thunk))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-once-call-timeout!: expected non-negative real timeout" timeout-secs))
  (let ((state (%fonce-state once))
        (deadline #f))
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((fx= s 2)
           (%fonce-val once))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-acq! state 0 1) 0)
               (let ((committed? #f)
                     (res #f))
                 (with-finally
                  (lambda ()
                    (set! res (thunk))
                    (%fonce-val-set! once res)
                    (set! committed? #t)
                    (if (not (%fonce-commit-fast-c! once))
                        (%once-finish-contended! once 2 #t))
                    res)
                  (lambda ()
                    (if (not committed?)
                        (if (not (%fonce-rollback-fast-c! once))
                            (%once-finish-contended! once 0 #f))))))
               (loop)))
          ((= timeout-secs 0)
           timeout-val)
          (else
           (if (not deadline)
               (set! deadline (+ (real-time) timeout-secs)))
           (if (<= (- deadline (real-time)) 0.0)
               timeout-val
               (if (%worker-ctx? (%carrier-wctx))
                   (let* ((entry (vector (%make-fxatom 0) #f 'timeout))
                          (tbox (cons #f #f))
                          (info (vector entry deadline tbox))
                          (res (##continuation-capture %once-park-timeout-cont! once info)))
                     (if (car tbox)
                         (begin
                           (%timer-cancel! (car tbox))
                           (set-car! tbox #f)))
                     (if (eq? res 'timeout)
                         (begin
                           (%once-unlink-timed! once entry)
                           timeout-val)
                         (loop)))
                   (begin
                     (thread-yield!)
                     (loop))))))))))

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


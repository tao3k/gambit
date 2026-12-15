;;;============================================================================

;;; File: "barrier.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Reusable Cyclic Fiber Barrier (fiber-barrier)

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

;; Wake all follower `%fiber-k` continuations drained from a completed barrier.
(define (%bar-wake-list! ws)
  (let wake ((cur ws))
    (if (pair? cur)
        (let ((wfk (car cur)))
          (%fk-val-set! wfk #f)
          (%wake-fk! wfk)
          (wake (cdr cur))))))

;; Leader zero-capture fast attempt: completes barrier and wakes followers iff
;; `remaining == 1`. Returns `#t` if leader completed, `#f` otherwise.
(define (%bar-try-leader! bar)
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
                (%bar-wake-list! woken)
                #t)
              #f))
        #f)))

;; Leaf-lock timer callback for `fiber-barrier-wait-timeout!`:
;; `entry` is 6-slot `#(est fk 'timeout tnode bar deadline)`.
;; Unlinks `entry` and refunds `remaining += 1` strictly iff `entry` is still
;; linked in `timed-q` (guaranteeing exact participant conservation and zero
;; double-refund across arbitrary concurrent timed waiters).
(define (%bar-timeout-entry! entry)
  (let* ((bar (vector-ref entry 4))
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
            (%bar-wake-list! woken)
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

;; Cold abort path for timed barrier park (`prev == 3` early completion, `4` early timeout).
(define (%bar-park-timeout-abort! ctx raw-k entry fk tc prev)
  (let ((tn (vector-ref entry 3)))
    (if tn
        (begin
          (%timer-cancel! tn)
          (vector-set! entry 3 #f))))
  (vector-set! entry 1 #f)
  (%free-fk! ctx fk)
  (if tc (%set-tc! tc))
  (%return-oneshot! raw-k (if (fx= prev 3) #f 'timeout)))

;; Timed barrier park using 6-slot entry `#(est fk 'timeout tnode bar deadline)`.
;; Pre-publish invariant: `entry[1]` (`fk`) and `entry[3]` (`tnode`) are written
;; strictly before `est: 0 -> 1` seq-cst CAS; zero post-publish mutation on commit.
(define (%bar-park-timeout-on-sched! ctx raw-k entry)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (bar (vector-ref entry 4))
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
          (vector-set! entry 1 #f)
          (%bar-wake-list! woken)
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #t))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) (vector-ref entry 5) 'barrier-timeout entry)))
          (vector-set! entry 3 tn)
          (let ((prev (%fxatom-cas-seq! (vector-ref entry 0) 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (%bar-park-timeout-abort! ctx raw-k entry fk tc prev)))))))

(define (%bar-park-timeout-cont! raw-k entry)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %bar-park-timeout-on-sched! ctx raw-k entry)))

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
            (if (%bar-try-leader! bar)
                #t
                (##continuation-capture %bar-park-cont! bar)))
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
             (%bar-wake-list! woken)
             #t)
           (let spin ()
             (thread-yield!)
             (if (fx= (%fxatom-load-acq gen) my-gen)
                 (spin)
                 #f)))))))

;; Zero-OFD timed barrier wait on fiber worker using 6-slot timed entry.
(define (%bar-wait-timeout-fiber! bar timeout-secs timeout-val)
  (if (%bar-try-leader! bar)
      #t
      (let* ((entry (vector (%make-fxatom 0) #f 'timeout #f bar (+ (real-time) timeout-secs)))
             (res (##continuation-capture %bar-park-timeout-cont! entry)))
        (let ((tn (vector-ref entry 3)))
          (if tn
              (begin
                (%timer-cancel! tn)
                (vector-set! entry 3 #f))))
        (vector-set! entry 1 #f)
        (if (eq? res 'timeout) timeout-val res))))

;; Cold OS-thread fallback for `fiber-barrier-wait-timeout!`.
(define (%bar-wait-timeout-os-thread! bar timeout-secs timeout-val)
  (let ((lock (%fbar-lock bar))
        (rem-box (%fbar-remaining bar))
        (entry (vector (%make-fxatom 1) #f 'timeout #f bar 0.0))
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
          (%bar-wake-list! woken)
          #t)
        (let ((est (vector-ref entry 0))
              (deadline (+ (real-time) timeout-secs)))
          (let spin ()
            (let ((s (%fxatom-load-acq est)))
              (cond
                ((fx= s 2) #f)
                ((>= (real-time) deadline)
                 (%bar-timeout-entry! entry)
                 (if (fx= (%fxatom-load-acq est) 4) timeout-val #f))
                (else
                 (thread-yield!)
                 (spin)))))))))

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
     (if (%bar-try-leader! bar) #t timeout-val))
    ((%worker-ctx? (%carrier-wctx))
     (%bar-wait-timeout-fiber! bar timeout-secs timeout-val))
    (else
     (%bar-wait-timeout-os-thread! bar timeout-secs timeout-val))))

;;;============================================================================

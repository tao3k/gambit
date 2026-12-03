;;;============================================================================

;;; File: "pubsub.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Reactive State Watch (fiber-watch) & Bounded Multi-Subscriber Broadcast
;;; Pub/Sub (fiber-broadcast):
;;;   - Wait-free atomic snapshot reads for fiber-watch (zero locks, zero torn reads)
;;;   - Power-of-2 bitmask ring & wait-free state/len for fiber-broadcast
;;;   - Waiter-count gated condvar broadcast eliminating condvar lock when idle

;;;----------------------------------------------------------------------------
;;; Reactive State Watch Channel (Wait-Free Atomic Snapshot + Version Tracking)
;;;
;;; `snap` holds an immutable pair `(version . value)` published via GC-safe
;;; release store (`%objbox-store-rel!`) and read wait-free via acquire load
;;; (`%objbox-load-acq`). `state` encodes `(version << 1) | closed_bit` in a
;;; 128B-padded atomic fixnum.

(define %FWATCH-SLOW (list 'fwatch-slow))

(define-type fiber-watch
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000011
  constructor: %make-fiber-watch
  predicate: fiber-watch?
  (mtx      %fwatch-mtx)
  (cv       %fwatch-cv)
  (state    %fwatch-state)                          ;; 128B-padded fxatom: (ver << 1) | closed
  (snap     %fwatch-snap)                           ;; 1-elem vector: (ver . val) atomic box
  (waiters  %fwatch-waiters  %fwatch-waiters-set!)  ;; fixnum non-fiber cv waiters parked under mtx
  (sel-lock %fwatch-sel-lock)                       ;; fxatom spinlock for select & fiber waiter queues
  (sel-cnt  %fwatch-sel-cnt)                        ;; fxatom count of parked select + fiber waiters (Dekker)
  (sel-rx   %fwatch-sel-rx   %fwatch-sel-rx-set!)   ;; list of 4-state fiber-select entries
  (wait-q   %fwatch-wait-q   %fwatch-wait-q-set!))  ;; list of parked fiber waiters (fk or timed-entry)

(define-type fiber-watch-receiver
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000012
  constructor: %make-fiber-watch-receiver
  predicate: fiber-watch-receiver?
  (watch %fwrx-watch)
  (seen  %fwrx-seen %fwrx-seen-set!)
  (val   %fwrx-val  %fwrx-val-set!))

(define (make-fiber-watch initial-value)
  (%make-fiber-watch
   (make-fiber-mutex)
   (make-fiber-condvar)
   (%make-padded-fxatom 0)
   (vector (cons 0 initial-value))
   0
   (%make-fxatom 0)
   (%make-fxatom 0)
   '()
   '()))

(define (%fwatch-unlink-waiter! w entry)
  (let ((slock (%fwatch-sel-lock w))
        (scnt (%fwatch-sel-cnt w)))
    (%spin-lock! slock)
    (let rm ((cur (%fwatch-wait-q w)) (prev #f))
      (cond
        ((null? cur) #!void)
        ((eq? (car cur) entry)
         (if prev
             (set-cdr! prev (cdr cur))
             (%fwatch-wait-q-set! w (cdr cur)))
         (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1)))
        (else (rm (cdr cur) cur))))
    (%spin-unlock! slock)))

;; Bounded SMP idle micro-spin for blocking fiber-watch subscribers:
;; spins only when `num_workers > 1` and current worker `lifo`/`dq` are empty,
;; bailing immediately if local work arrives or `w.state` advances/closes.
(define (%fwatch-spin-wait-c! rx ctx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
     ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
     ___SCMOBJ ___out = ___FAL;
     if (___INT(___sch_f[1]) > 1 && ___ctx_f[6] == ___FAL) {
       ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
       ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
       ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
       if (___INT(___atomic_word_load(___dt_p, 0)) <= ___INT(___atomic_word_load(___dh_p, 0))) {
         ___WORD *___rf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
         ___WORD *___wf = ___BODY_AS(___rf[1], ___tSTRUCTURE);
         ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___wf[3], ___tVECTOR));
         ___WORD ___seen = ___INT(___rf[2]);
         int ___sp;
         for (___sp = 0; ___sp < 48; ___sp++) {
           ___WORD ___pmax = (___sp < 4) ? (((___WORD)1) << ___sp) : 16;
           ___WORD ___p;
           for (___p = 0; ___p < ___pmax; ___p++) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
           }
           ___WORD ___s0 = ___INT(___atomic_word_load(___stp, 0));
           if ((___s0 >> 1) > ___seen || (___s0 & 1) != 0) {
             ___out = ___TRU;
             break;
           }
           if (___ctx_f[6] != ___FAL ||
               ___INT(___atomic_word_load(___dt_p, 0)) > ___INT(___atomic_word_load(___dh_p, 0))) {
             break;
           }
         }
       }
     }
     ___RESULT = ___out;"
    rx ctx)
   #f))

;; Zero-convoy Dekker fiber parker for fiber-watch subscribers: never acquires
;; `w.mtx` on park or wake, eliminating producer-subscriber mutex convoys.
(define (%fwatch-park-on-sched! ctx raw-k rx)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (w (%fwrx-watch rx))
         (seen (%fwrx-seen rx))
         (slock (%fwatch-sel-lock w))
         (scnt (%fwatch-sel-cnt w))
         (st (%fwatch-state w))
         (parked? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! slock)
    (%fxatom-set-seq! scnt (fx+ (##vector-ref scnt 0) 1))
    (%seq-cst-fence!)
    (let ((s (%fxatom-load-seq st)))
      (if (or (fx> (fxarithmetic-shift-right s 1) seen)
              (fx= (fxand s 1) 1))
          (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1))
          (begin
            (%fwatch-wait-q-set! w (cons fk (%fwatch-wait-q w)))
            (set! parked? #t))))
    (%spin-unlock! slock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #t)))))

(define (%fwatch-park-cont! raw-k rx)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fwatch-park-on-sched! ctx raw-k rx)))

(define (%fwatch-park-timeout-on-sched! ctx raw-k args)
  (let* ((rx (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (w (%fwrx-watch rx))
         (seen (%fwrx-seen rx))
         (slock (%fwatch-sel-lock w))
         (scnt (%fwatch-sel-cnt w))
         (st (%fwatch-state w))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (parked? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! slock)
    (%fxatom-set-seq! scnt (fx+ (##vector-ref scnt 0) 1))
    (%seq-cst-fence!)
    (let ((s (%fxatom-load-seq st)))
      (if (or (fx> (fxarithmetic-shift-right s 1) seen)
              (fx= (fxand s 1) 1))
          (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1))
          (begin
            (%fwatch-wait-q-set! w (cons entry (%fwatch-wait-q w)))
            (set! parked? #t))))
    (%spin-unlock! slock)
    (if (not parked?)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #t))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (%fwatch-unlink-waiter! w entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (%fwatch-park-timeout-cont! raw-k rx info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fwatch-park-timeout-on-sched! ctx raw-k (cons rx info))))

(define (%fwatch-wake-selects! w)
  (let ((slock (%fwatch-sel-lock w))
        (sels '())
        (ws '()))
    (%spin-lock! slock)
    (set! sels (%fwatch-sel-rx w))
    (set! ws (%fwatch-wait-q w))
    (if (pair? sels) (%fwatch-sel-rx-set! w '()))
    (if (pair? ws) (%fwatch-wait-q-set! w '()))
    (%fxatom-set-seq! (%fwatch-sel-cnt w) 0)
    (%spin-unlock! slock)
    (if (pair? sels) (%wake-select-list! sels))
    (let wloop ((cur ws))
      (if (pair? cur)
          (let ((item (car cur)))
            (if (%fiber-k? item)
                (begin
                  (%fk-val-set! item #t)
                  (%wake-fk! item))
                (let ((c (%timed-entry-claim! item)))
                  (if (%fiber-k? c)
                      (begin
                        (%fk-val-set! c #t)
                        (%wake-fk! c)))))
            (wloop (cdr cur)))))))

;; Wait-free non-blocking receive helper for fiber-select: returns the new
;; snapshot value (refreshing `fiber-watch-borrow`), #!eof iff closed with no
;; unseen update, or `empty` when caught up and open.
(define (%fwatch-try-recv! rx empty)
  (let* ((w (%fwrx-watch rx))
         (snap-box (%fwatch-snap w))
         (st (%fwatch-state w))
         (snap (%objbox-load-acq snap-box)))
    (cond
      ((fx> (car snap) (%fwrx-seen rx))
       (%fwrx-seen-set! rx (car snap))
       (%fwrx-val-set! rx (cdr snap))
       (cdr snap))
      ((fx= (fxand (%fxatom-load-acq st) 1) 1)
       (let ((snap2 (%objbox-load-acq snap-box)))
         (if (fx> (car snap2) (%fwrx-seen rx))
             (begin
               (%fwrx-seen-set! rx (car snap2))
               (%fwrx-val-set! rx (cdr snap2))
               (cdr snap2))
             #!eof)))
      (else empty))))

(define (fiber-watch-version w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-version: expected fiber-watch" w))
  (fxarithmetic-shift-right (%fxatom-load-acq (%fwatch-state w)) 1))

(define (fiber-watch-ref w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-ref: expected fiber-watch" w))
  (cdr (%objbox-load-acq (%fwatch-snap w))))

(define (fiber-watch-closed? w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-closed?: expected fiber-watch" w))
  (fx= (fxand (%fxatom-load-acq (%fwatch-state w)) 1) 1))

;; Fused single-C-call uncontended watch publish: acquires `w.mtx` via acquire
;; CAS, fills `car(snap-pair)` with `next-ver` (private pre-allocated pair),
;; publishes via GC-safe release store, updates `state`, checks waiters,
;; unlocks `w.mtx`, executes Dekker seq_cst fence, and inspects `sel-cnt`.
;; Returns: 0 (done), 1 (wake selects), 2 (waiters > 0, holds mtx),
;;          3 (unlock contended, holds mtx), -1 (mtx busy),
;;          -2 (closed, unlocked), -3 (closed & unlock contended, holds mtx).
(define (%fwatch-send-fast-c! w snap-pair)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___wf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___mf = ___BODY_AS(___wf[1], ___tSTRUCTURE);
     ___VOLATILE ___WORD *___mp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___mf[1], ___tVECTOR));
     if (___atomic_word_cas(___mp, ___FIX(0), ___FIX(1), 1) != ___FIX(0)) {
       ___RESULT = ___FIX(-1);
     } else {
       ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___wf[3], ___tVECTOR));
       ___WORD ___s = ___INT(___atomic_word_load(___stp, 0));
       if ((___s & 1) != 0) {
         if (___atomic_word_cas(___mp, ___FIX(1), ___FIX(0), 2) == ___FIX(1)) {
           ___RESULT = ___FIX(-2);
         } else {
           ___RESULT = ___FIX(-3);
         }
       } else {
         ___WORD ___nv = (___s >> 1) + 1;
         ___SETCAR(___ARG2, ___FIX(___nv));
         ___SCMOBJ ___sbox = ___wf[4];
         ___WORD *___sp = ___BODY_AS(___sbox, ___tVECTOR);
         ___gc_atomic_slot_store_release(___ps, ___sbox, ___sp, ___ARG2,
                                         ___EXT(___gc_write_barrier_slow),
                                         ___EXT(___gc_satb_barrier_val));
         ___atomic_word_store(___stp, ___FIX(___nv << 1), 4);
         if (___INT(___wf[5]) > 0) {
           ___RESULT = ___FIX(2);
         } else if (___atomic_word_cas(___mp, ___FIX(1), ___FIX(0), 2) != ___FIX(1)) {
           ___RESULT = ___FIX(3);
         } else {
           ___atomic_fence_order(4);
           ___VOLATILE ___WORD *___scp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___wf[7], ___tVECTOR));
           ___RESULT = (___INT(___atomic_word_load(___scp, 0)) > 0) ? ___FIX(1) : ___FIX(0);
         }
       }
     }"
    w snap-pair)
   -1))

(define (fiber-watch-send! w new-val)
  (if (not (fiber-watch? w))
      (error "fiber-watch-send!: expected fiber-watch" w))
  (let* ((snap (cons 0 new-val))
         (rc (%fwatch-send-fast-c! w snap)))
    (cond
      ((fx= rc 0) #!void)
      ((fx= rc 1)
       (%fwatch-wake-selects! w)
       #!void)
      ((fx= rc 2)
       (fiber-condvar-broadcast! (%fwatch-cv w))
       (%fmtx-unlock-fast! (%fwatch-mtx w))
       (%seq-cst-fence!)
       (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
           (%fwatch-wake-selects! w))
       #!void)
      ((fx= rc 3)
       (%fmtx-unlock-checked! (%fwatch-mtx w))
       (%seq-cst-fence!)
       (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
           (%fwatch-wake-selects! w))
       #!void)
      ((fx= rc -2)
       (error "fiber-watch-send!: watch is closed" w))
      ((fx= rc -3)
       (%fmtx-unlock-checked! (%fwatch-mtx w))
       (error "fiber-watch-send!: watch is closed" w))
      (else
       (let ((mtx (%fwatch-mtx w))
             (closed? #f))
         (fiber-mutex-lock! mtx)
         (let* ((st (%fwatch-state w))
                (s (%fxatom-load-rlx st)))
           (if (fx= (fxand s 1) 1)
               (set! closed? #t)
               (let ((next-ver (fx+ (fxarithmetic-shift-right s 1) 1)))
                 (set-car! snap next-ver)
                 (%objbox-store-rel! (%fwatch-snap w) snap)
                 (%fxatom-set-seq! st (fxarithmetic-shift-left next-ver 1))
                 (if (fx> (%fwatch-waiters w) 0)
                     (fiber-condvar-broadcast! (%fwatch-cv w))))))
         (%fmtx-unlock-fast! mtx)
         (if closed?
             (error "fiber-watch-send!: watch is closed" w))
         (%seq-cst-fence!)
         (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
             (%fwatch-wake-selects! w))
         #!void)))))

(define (fiber-watch-modify! w proc)
  (if (not (fiber-watch? w))
      (error "fiber-watch-modify!: expected fiber-watch" w))
  (if (not (procedure? proc))
      (error "fiber-watch-modify!: expected procedure" proc))
  (let ((nv
         (with-fiber-mutex
          (%fwatch-mtx w)
          (lambda ()
            (let* ((st (%fwatch-state w))
                   (s (%fxatom-load-rlx st)))
              (if (fx= (fxand s 1) 1)
                  (error "fiber-watch-modify!: watch is closed" w))
              (let* ((cur-snap (%objbox-load-acq (%fwatch-snap w)))
                     (res (proc (cdr cur-snap)))
                     (next-ver (fx+ (fxarithmetic-shift-right s 1) 1)))
                (%objbox-store-rel! (%fwatch-snap w) (cons next-ver res))
                (%fxatom-set-seq! st (fxarithmetic-shift-left next-ver 1))
                (if (fx> (%fwatch-waiters w) 0)
                    (fiber-condvar-broadcast! (%fwatch-cv w)))
                res))))))
    (%seq-cst-fence!)
    (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
        (%fwatch-wake-selects! w))
    nv))

;; Zero-spurious-wake conditional watch update: compares `new-val` against the
;; current snapshot using `eq-proc` (default `#f` -> built-in `equal?`). If
;; equal, skips version increment and wakes zero subscribers (returning #f);
;; if modified, publishes the new snapshot, wakes waiters/selects, and returns #t.
(define (fiber-watch-send-if-modified! w new-val #!optional (eq-proc #f))
  (if (not (fiber-watch? w))
      (error "fiber-watch-send-if-modified!: expected fiber-watch" w))
  (if (and eq-proc (not (procedure? eq-proc)))
      (error "fiber-watch-send-if-modified!: expected procedure or #f" eq-proc))
  (let ((changed?
         (if (not eq-proc)
             ;; Zero-closure, zero-with-finally fast path for default `equal?`
             (let ((mtx (%fwatch-mtx w))
                   (closed? #f)
                   (mod? #f))
               (%fmtx-lock-fast! mtx)
               (let* ((st (%fwatch-state w))
                      (s (%fxatom-load-rlx st)))
                 (if (fx= (fxand s 1) 1)
                     (set! closed? #t)
                     (let ((cur-val (cdr (%objbox-load-acq (%fwatch-snap w)))))
                       (if (not (equal? cur-val new-val))
                           (let ((next-ver (fx+ (fxarithmetic-shift-right s 1) 1)))
                             (%objbox-store-rel! (%fwatch-snap w) (cons next-ver new-val))
                             (%fxatom-set-seq! st (fxarithmetic-shift-left next-ver 1))
                             (if (fx> (%fwatch-waiters w) 0)
                                 (fiber-condvar-broadcast! (%fwatch-cv w)))
                             (set! mod? #t))))))
               (%fmtx-unlock-fast! mtx)
               (if closed?
                   (error "fiber-watch-send-if-modified!: watch is closed" w))
               mod?)
             (with-fiber-mutex
              (%fwatch-mtx w)
              (lambda ()
                (let* ((st (%fwatch-state w))
                       (s (%fxatom-load-rlx st)))
                  (if (fx= (fxand s 1) 1)
                      (error "fiber-watch-send-if-modified!: watch is closed" w))
                  (let ((cur-snap (%objbox-load-acq (%fwatch-snap w))))
                    (if (eq-proc (cdr cur-snap) new-val)
                        #f
                        (let ((next-ver (fx+ (fxarithmetic-shift-right s 1) 1)))
                          (%objbox-store-rel! (%fwatch-snap w) (cons next-ver new-val))
                          (%fxatom-set-seq! st (fxarithmetic-shift-left next-ver 1))
                          (if (fx> (%fwatch-waiters w) 0)
                              (fiber-condvar-broadcast! (%fwatch-cv w)))
                          #t)))))))))
    (if changed?
        (begin
          (%seq-cst-fence!)
          (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
              (%fwatch-wake-selects! w))))
    changed?))

;; Fused single-C-call uncontended watch replace: acquires `w.mtx`, reads
;; previous snapshot value into `car(out-pair)`, publishes `snap-pair` with
;; release semantics, updates `state`, checks waiters, unlocks `w.mtx`,
;; executes Dekker seq_cst fence, and inspects `sel-cnt`.
(define (%fwatch-send-replace-fast-c! w snap-pair out-pair)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___wf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___mf = ___BODY_AS(___wf[1], ___tSTRUCTURE);
     ___VOLATILE ___WORD *___mp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___mf[1], ___tVECTOR));
     if (___atomic_word_cas(___mp, ___FIX(0), ___FIX(1), 1) != ___FIX(0)) {
       ___RESULT = ___FIX(-1);
     } else {
       ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___wf[3], ___tVECTOR));
       ___WORD ___s = ___INT(___atomic_word_load(___stp, 0));
       if ((___s & 1) != 0) {
         if (___atomic_word_cas(___mp, ___FIX(1), ___FIX(0), 2) == ___FIX(1)) {
           ___RESULT = ___FIX(-2);
         } else {
           ___RESULT = ___FIX(-3);
         }
       } else {
         ___SCMOBJ ___sbox = ___wf[4];
         ___WORD *___sp = ___BODY_AS(___sbox, ___tVECTOR);
         ___SCMOBJ ___old_snap = ___gc_atomic_slot_load(___sp, 1);
         ___SCMOBJ ___old_val = ___CDR(___old_snap);
         ___SETCAR(___ARG3, ___old_val);
         ___WORD ___nv = (___s >> 1) + 1;
         ___SETCAR(___ARG2, ___FIX(___nv));
         ___gc_atomic_slot_store_release(___ps, ___sbox, ___sp, ___ARG2,
                                         ___EXT(___gc_write_barrier_slow),
                                         ___EXT(___gc_satb_barrier_val));
         ___atomic_word_store(___stp, ___FIX(___nv << 1), 4);
         if (___INT(___wf[5]) > 0) {
           ___RESULT = ___FIX(2);
         } else if (___atomic_word_cas(___mp, ___FIX(1), ___FIX(0), 2) != ___FIX(1)) {
           ___RESULT = ___FIX(3);
         } else {
           ___atomic_fence_order(4);
           ___VOLATILE ___WORD *___scp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___wf[7], ___tVECTOR));
           ___RESULT = (___INT(___atomic_word_load(___scp, 0)) > 0) ? ___FIX(1) : ___FIX(0);
         }
       }
     }"
    w snap-pair out-pair)
   -1))

;; Atomically replaces the watch value, bumps version, wakes waiters/selects,
;; and returns the previous value.
(define (fiber-watch-send-replace! w new-val)
  (if (not (fiber-watch? w))
      (error "fiber-watch-send-replace!: expected fiber-watch" w))
  (let* ((snap (cons 0 new-val))
         (out (cons #f #f))
         (rc (%fwatch-send-replace-fast-c! w snap out)))
    (cond
      ((fx= rc 0) (car out))
      ((fx= rc 1)
       (%fwatch-wake-selects! w)
       (car out))
      ((fx= rc 2)
       (fiber-condvar-broadcast! (%fwatch-cv w))
       (%fmtx-unlock-fast! (%fwatch-mtx w))
       (%seq-cst-fence!)
       (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
           (%fwatch-wake-selects! w))
       (car out))
      ((fx= rc 3)
       (%fmtx-unlock-checked! (%fwatch-mtx w))
       (%seq-cst-fence!)
       (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
           (%fwatch-wake-selects! w))
       (car out))
      ((fx= rc -2)
       (error "fiber-watch-send-replace!: watch is closed" w))
      ((fx= rc -3)
       (%fmtx-unlock-checked! (%fwatch-mtx w))
       (error "fiber-watch-send-replace!: watch is closed" w))
      (else
       (let ((mtx (%fwatch-mtx w))
             (closed? #f)
             (old-val #f))
         (fiber-mutex-lock! mtx)
         (let* ((st (%fwatch-state w))
                (s (%fxatom-load-rlx st)))
           (if (fx= (fxand s 1) 1)
               (set! closed? #t)
               (let ((cur-snap (%objbox-load-acq (%fwatch-snap w)))
                     (next-ver (fx+ (fxarithmetic-shift-right s 1) 1)))
                 (set! old-val (cdr cur-snap))
                 (set-car! snap next-ver)
                 (%objbox-store-rel! (%fwatch-snap w) snap)
                 (%fxatom-set-seq! st (fxarithmetic-shift-left next-ver 1))
                 (if (fx> (%fwatch-waiters w) 0)
                     (fiber-condvar-broadcast! (%fwatch-cv w))))))
         (%fmtx-unlock-fast! mtx)
         (if closed?
             (error "fiber-watch-send-replace!: watch is closed" w))
         (%seq-cst-fence!)
         (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
             (%fwatch-wake-selects! w))
         old-val)))))

(define (fiber-watch-close! w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-close!: expected fiber-watch" w))
  (let ((mtx (%fwatch-mtx w))
        (did-close? #f))
    (%fmtx-lock-fast! mtx)
    (let* ((st (%fwatch-state w))
           (s (%fxatom-load-rlx st)))
      (if (fx= (fxand s 1) 0)
          (begin
            (%fxatom-set-seq! st (fxior s 1))
            (set! did-close? #t)
            (if (fx> (%fwatch-waiters w) 0)
                (fiber-condvar-broadcast! (%fwatch-cv w))))))
    (%fmtx-unlock-fast! mtx)
    (if did-close?
        (begin
          (%seq-cst-fence!)
          (if (fx> (%fxatom-load-rlx (%fwatch-sel-cnt w)) 0)
              (%fwatch-wake-selects! w)))))
  #!void)

(define (fiber-watch-subscribe w)
  (if (not (fiber-watch? w))
      (error "fiber-watch-subscribe: expected fiber-watch" w))
  (let ((snap (%objbox-load-acq (%fwatch-snap w))))
    (%make-fiber-watch-receiver w (car snap) (cdr snap))))

(define (fiber-watch-borrow rx)
  (if (not (fiber-watch-receiver? rx))
      (error "fiber-watch-borrow: expected fiber-watch-receiver" rx))
  (%fwrx-val rx))

;; Wait-free snapshot refresh returning the latest value and advancing `rx` seen.
(define (fiber-watch-borrow-and-update rx)
  (if (not (fiber-watch-receiver? rx))
      (error "fiber-watch-borrow-and-update: expected fiber-watch-receiver" rx))
  (let* ((w (%fwrx-watch rx))
         (snap (%objbox-load-acq (%fwatch-snap w))))
    (if (fx> (car snap) (%fwrx-seen rx))
        (begin
          (%fwrx-seen-set! rx (car snap))
          (%fwrx-val-set! rx (cdr snap))))
    (%fwrx-val rx)))

(define (fiber-watch-has-changed? rx)
  (if (not (fiber-watch-receiver? rx))
      (error "fiber-watch-has-changed?: expected fiber-watch-receiver" rx))
  (fx> (car (%objbox-load-acq (%fwatch-snap (%fwrx-watch rx))))
       (%fwrx-seen rx)))

;; Wait until watch publishes a newer version than `rx` last observed (returns #t
;; and refreshes `fiber-watch-borrow`), watch closes with no unseen updates
;; (returns #!eof), or optional relative `timeout-secs` expires (returns #f).
(define (fiber-watch-changed! rx #!optional (timeout-secs #f))
  (if (not (fiber-watch-receiver? rx))
      (error "fiber-watch-changed!: expected fiber-watch-receiver" rx))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-watch-changed!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((w (%fwrx-watch rx))
         (snap-box (%fwatch-snap w))
         (st (%fwatch-state w))
         (snap (%objbox-load-acq snap-box)))
    (cond
      ;; Wait-free fast path: newer snapshot already published
      ((fx> (car snap) (%fwrx-seen rx))
       (%fwrx-seen-set! rx (car snap))
       (%fwrx-val-set! rx (cdr snap))
       #t)
      ;; Wait-free closed check (re-read snap after observing closed to never miss final send)
      ((fx= (fxand (%fxatom-load-acq st) 1) 1)
       (let ((snap2 (%objbox-load-acq snap-box)))
         (if (fx> (car snap2) (%fwrx-seen rx))
             (begin
               (%fwrx-seen-set! rx (car snap2))
               (%fwrx-val-set! rx (cdr snap2))
               #t)
             #!eof)))
      ((and timeout-secs (= timeout-secs 0))
       #f)
      (else
       (let ((wctx (%carrier-wctx)))
         (if (%worker-ctx? wctx)
             ;; Lock-free fiber path: zero w.mtx on park or wake!
             (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
               (let loop ()
                 (let ((cur (%objbox-load-acq snap-box)))
                   (cond
                     ((fx> (car cur) (%fwrx-seen rx))
                      (%fwrx-seen-set! rx (car cur))
                      (%fwrx-val-set! rx (cdr cur))
                      #t)
                     ((fx= (fxand (%fxatom-load-acq st) 1) 1)
                      (let ((cur2 (%objbox-load-acq snap-box)))
                        (if (fx> (car cur2) (%fwrx-seen rx))
                            (begin
                              (%fwrx-seen-set! rx (car cur2))
                              (%fwrx-val-set! rx (cdr cur2))
                              #t)
                            #!eof)))
                     ((%fwatch-spin-wait-c! rx (%carrier-wctx))
                      (loop))
                     (deadline
                      (if (<= (- deadline (real-time)) 0.0)
                          #f
                          (let* ((entry (vector (%make-fxatom 0) #f #f))
                                 (tbox (cons #f #f))
                                 (info (vector entry deadline tbox))
                                 (res (##continuation-capture %fwatch-park-timeout-cont! rx info)))
                            (if (car tbox)
                                (begin
                                  (%timer-cancel! (car tbox))
                                  (set-car! tbox #f)))
                            (if (eq? res #t)
                                (loop)
                                (begin
                                  (%fwatch-unlink-waiter! w entry)
                                  #f)))))
                     (else
                      (##continuation-capture %fwatch-park-cont! rx)
                      (loop))))))
             ;; Non-fiber OS-thread fallback path
             (let ((mtx (%fwatch-mtx w))
                   (cv (%fwatch-cv w))
                   (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
               (with-fiber-mutex
                mtx
                (lambda ()
                  (%fwatch-waiters-set! w (fx+ (%fwatch-waiters w) 1))
                  (with-finally
                   (lambda ()
                     (let loop ()
                       (let ((cur (%objbox-load-acq snap-box)))
                         (cond
                           ((fx> (car cur) (%fwrx-seen rx))
                            (%fwrx-seen-set! rx (car cur))
                            (%fwrx-val-set! rx (cdr cur))
                            #t)
                           ((fx= (fxand (%fxatom-load-acq st) 1) 1)
                            #!eof)
                           (deadline
                            (let ((rem (- deadline (real-time))))
                              (if (<= rem 0.0)
                                  #f
                                  (begin
                                    (fiber-condvar-wait! cv mtx rem)
                                    (loop)))))
                           (else
                            (fiber-condvar-wait! cv mtx)
                            (loop))))))
                   (lambda ()
                     (%fwatch-waiters-set! w (fx- (%fwatch-waiters w) 1)))))))))))))

;; Internal helper: blocks until a newer snapshot arrives (refreshing `rx` and
;; returning 'changed), watch closes with no unseen update (returning #!eof),
;; or absolute `deadline` expires (returning 'timeout). Uses zero-convoy Dekker
;; fiber parking on fiber workers and mutex/condvar fallback on non-fiber threads.
(define (%fwatch-wait-next-deadline! w rx deadline)
  (let ((snap-box (%fwatch-snap w))
        (st (%fwatch-state w)))
    (if (%worker-ctx? (%carrier-wctx))
        (let loop ()
          (let ((cur (%objbox-load-acq snap-box)))
            (cond
              ((fx> (car cur) (%fwrx-seen rx))
               (%fwrx-seen-set! rx (car cur))
               (%fwrx-val-set! rx (cdr cur))
               'changed)
              ((fx= (fxand (%fxatom-load-acq st) 1) 1)
               (let ((cur2 (%objbox-load-acq snap-box)))
                 (if (fx> (car cur2) (%fwrx-seen rx))
                     (begin
                       (%fwrx-seen-set! rx (car cur2))
                       (%fwrx-val-set! rx (cdr cur2))
                       'changed)
                     #!eof)))
              ((%fwatch-spin-wait-c! rx (%carrier-wctx))
               (loop))
              (deadline
               (if (<= (- deadline (real-time)) 0.0)
                   'timeout
                   (let* ((entry (vector (%make-fxatom 0) #f #f))
                          (tbox (cons #f #f))
                          (info (vector entry deadline tbox))
                          (res (##continuation-capture %fwatch-park-timeout-cont! rx info)))
                     (if (car tbox)
                         (begin
                           (%timer-cancel! (car tbox))
                           (set-car! tbox #f)))
                     (if (eq? res #t)
                         (loop)
                         (begin
                           (%fwatch-unlink-waiter! w entry)
                           'timeout)))))
              (else
               (##continuation-capture %fwatch-park-cont! rx)
               (loop)))))
        (let ((mtx (%fwatch-mtx w))
              (cv (%fwatch-cv w)))
          (with-fiber-mutex
           mtx
           (lambda ()
             (%fwatch-waiters-set! w (fx+ (%fwatch-waiters w) 1))
             (with-finally
              (lambda ()
                (let loop ()
                  (let ((cur (%objbox-load-acq snap-box)))
                    (cond
                      ((fx> (car cur) (%fwrx-seen rx))
                       (%fwrx-seen-set! rx (car cur))
                       (%fwrx-val-set! rx (cdr cur))
                       'changed)
                      ((fx= (fxand (%fxatom-load-acq st) 1) 1)
                       #!eof)
                      (deadline
                       (let ((rem (- deadline (real-time))))
                         (if (<= rem 0.0)
                             'timeout
                             (begin
                               (fiber-condvar-wait! cv mtx rem)
                               (loop)))))
                      (else
                       (fiber-condvar-wait! cv mtx)
                       (loop))))))
              (lambda ()
                (%fwatch-waiters-set! w (fx- (%fwatch-waiters w) 1))))))))))

;; Reactive predicate wait: checks the latest snapshot immediately (zero lock)
;; and loops across version transitions until `(pred val)` returns truthy
;; (returning `val`), the watch closes without a matching value (returning
;; `#!eof`), or optional relative `timeout-secs` expires (returning `timeout-val`).
;; `pred` is strictly invoked outside the watch mutex so re-entrant watch reads,
;; yields, or exceptions never deadlock or poison the watch.
(define (fiber-watch-wait-for! rx pred #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-watch-receiver? rx))
      (error "fiber-watch-wait-for!: expected fiber-watch-receiver" rx))
  (if (not (procedure? pred))
      (error "fiber-watch-wait-for!: expected procedure" pred))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-watch-wait-for!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((w (%fwrx-watch rx))
         (snap-box (%fwatch-snap w))
         (st (%fwatch-state w))
         (snap (%objbox-load-acq snap-box)))
    (if (fx> (car snap) (%fwrx-seen rx))
        (begin
          (%fwrx-seen-set! rx (car snap))
          (%fwrx-val-set! rx (cdr snap))))
    (let ((v0 (%fwrx-val rx)))
      (if (pred v0)
          v0
          (cond
            ((fx= (fxand (%fxatom-load-acq st) 1) 1)
             (let ((snap2 (%objbox-load-acq snap-box)))
               (if (fx> (car snap2) (%fwrx-seen rx))
                   (begin
                     (%fwrx-seen-set! rx (car snap2))
                     (%fwrx-val-set! rx (cdr snap2))
                     (let ((v2 (cdr snap2)))
                       (if (pred v2) v2 #!eof)))
                   #!eof)))
            ((and timeout-secs (= timeout-secs 0))
             timeout-val)
            (else
             (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
               (let loop ()
                 (let ((res (%fwatch-wait-next-deadline! w rx deadline)))
                   (cond
                     ((eq? res 'changed)
                      (let ((v (%fwrx-val rx)))
                        (if (pred v) v (loop))))
                     ((eq? res 'timeout)
                      timeout-val)
                     (else #!eof)))))))))))

;;;----------------------------------------------------------------------------
;;; Bounded Multi-Subscriber Broadcast Channel (fiber-broadcast)
;;;
;;; Power-of-2 bitmask ring buffer (`ring-cap >= cap`, `mask = ring-cap - 1`):
;;; producers never block on slow subscribers; lagging subscribers clamp safely
;;; to `[tail - cap]` with exact cumulative lag tracking, wait-free `closed?`
;;; and `len`, and zero condvar lock when no receivers are parked.

(define %FBC-EMPTY (list 'fbc-empty))
(define %FBC-RETRY (list 'fbc-retry))

(define-type fiber-broadcast
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000013
  constructor: %make-fiber-broadcast
  predicate: fiber-broadcast?
  (mtx      %fbc-mtx)
  (cv       %fbc-cv)
  (cap      %fbc-cap)                           ;; exact logical retention window >= 1
  (mask     %fbc-mask)                          ;; ring-cap - 1 (power-of-2 bitmask)
  (buf      %fbc-buf)                           ;; vector of size ring-cap
  (state    %fbc-state)                         ;; 128B-padded fxatom: (tail << 1) | closed
  (waiters  %fbc-waiters  %fbc-waiters-set!)    ;; fixnum non-fiber cv waiters parked under mtx
  (sel-lock %fbc-sel-lock)                      ;; fxatom spinlock for select & fiber waiter queues
  (sel-cnt  %fbc-sel-cnt)                       ;; fxatom count of parked select + fiber waiters (Dekker)
  (sel-rx   %fbc-sel-rx   %fbc-sel-rx-set!)     ;; list of 4-state fiber-select entries
  (seq      %fbc-seq)                           ;; per-slot seqlock vector: 0, (t<<1)|1 writing, (t+1)<<1 committed
  (wait-q   %fbc-wait-q   %fbc-wait-q-set!))    ;; list of parked fiber waiters (fk or timed-entry) under sel-lock

(define-type fiber-broadcast-receiver
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000014
  constructor: %make-fiber-broadcast-receiver
  predicate: fiber-broadcast-receiver?
  (bc     %fbcrx-bc)
  (next   %fbcrx-next   %fbcrx-next-set!)
  (lagged %fbcrx-lagged %fbcrx-lagged-set!))

(define (make-fiber-broadcast capacity)
  (if (or (not (fixnum? capacity)) (fx< capacity 1))
      (error "make-fiber-broadcast: expected positive fixnum capacity" capacity))
  (let ((ring-cap
         (let lp ((n 1))
           (if (fx< n capacity)
               (lp (fxarithmetic-shift-left n 1))
               n))))
    (%make-fiber-broadcast
     (make-fiber-mutex)
     (make-fiber-condvar)
     capacity
     (fx- ring-cap 1)
     (make-vector ring-cap #f)
     (%make-padded-fxatom 0)
     0
     (%make-fxatom 0)
     (%make-fxatom 0)
     '()
     (make-vector ring-cap 0)
     '())))

;; Seqlock writer helper (called while holding `bc.mtx`): publishes relaxed odd
;; seq (ordered before payload by the following release store), writes
;; GC/SATB-barriered payload with release semantics, then commits even seq.
(define (%fbc-write-slot-c! bc idx t val)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___idx = ___INT(___ARG2);
     ___WORD ___t = ___INT(___ARG3);
     ___SCMOBJ ___buf = ___f[5];
     ___SCMOBJ ___seq = ___f[11];
     ___VOLATILE ___WORD *___sp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR) + ___idx);
     ___WORD *___bp = ___BODY_AS(___buf, ___tVECTOR) + ___idx;
     ___atomic_word_store(___sp, ___FIX((___t << 1) | 1), 0);
     ___gc_atomic_slot_store_release(___ps, ___buf, ___bp, ___ARG4,
                                     ___EXT(___gc_write_barrier_slow),
                                     ___EXT(___gc_satb_barrier_val));
     ___atomic_word_store(___sp, ___FIX((___t + 1) << 1), 2);
     ___RESULT = ___VOID;"
    bc idx t val)
   (vector-set! (%fbc-buf bc) idx val)))

;; Fused single-C-call uncontended broadcast publish: acquires `bc.mtx` via
;; acquire CAS, publishes seqlock slot + `state`, checks waiters, unlocks `bc.mtx`,
;; executes Dekker seq_cst fence, and inspects `sel-cnt`.
;; Returns:
;;    0 : sent, unlocked, no waiters, no selects (done)
;;    1 : sent, unlocked, no waiters, sel-cnt > 0 (caller wakes selects)
;;    2 : sent, waiters > 0 (still holds mtx; caller broadcasts cv & unlocks)
;;    3 : sent, no waiters, unlock CAS contended (still holds mtx; caller runs %fmtx-unlock-checked!)
;;   -1 : mutex busy (not locked; caller runs generic locked path)
;;   -2 : broadcast closed (unlocked cleanly; caller raises closed error)
;;   -3 : broadcast closed & unlock CAS contended (still holds mtx; caller unlocks & raises)
(define (%fbc-send-fast-c! bc val)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___bf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___mf = ___BODY_AS(___bf[1], ___tSTRUCTURE);
     ___VOLATILE ___WORD *___mp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___mf[1], ___tVECTOR));
     if (___atomic_word_cas(___mp, ___FIX(0), ___FIX(1), 1) != ___FIX(0)) {
       ___RESULT = ___FIX(-1);
     } else {
       ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[6], ___tVECTOR));
       ___WORD ___s = ___INT(___atomic_word_load(___stp, 0));
       if ((___s & 1) != 0) {
         if (___atomic_word_cas(___mp, ___FIX(1), ___FIX(0), 2) == ___FIX(1)) {
           ___RESULT = ___FIX(-2);
         } else {
           ___RESULT = ___FIX(-3);
         }
       } else {
         ___WORD ___t = ___s >> 1;
         ___WORD ___idx = ___t & ___INT(___bf[4]);
         ___SCMOBJ ___buf = ___bf[5];
         ___SCMOBJ ___seq = ___bf[11];
         ___VOLATILE ___WORD *___sp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR) + ___idx);
         ___WORD *___bp = ___BODY_AS(___buf, ___tVECTOR) + ___idx;
         ___atomic_word_store(___sp, ___FIX((___t << 1) | 1), 0);
         ___gc_atomic_slot_store_release(___ps, ___buf, ___bp, ___ARG2,
                                         ___EXT(___gc_write_barrier_slow),
                                         ___EXT(___gc_satb_barrier_val));
         ___atomic_word_store(___sp, ___FIX((___t + 1) << 1), 2);
         ___atomic_word_store(___stp, ___FIX((___t + 1) << 1), 4);
         if (___INT(___bf[7]) > 0) {
           ___RESULT = ___FIX(2);
         } else if (___atomic_word_cas(___mp, ___FIX(1), ___FIX(0), 2) != ___FIX(1)) {
           ___RESULT = ___FIX(3);
         } else {
           ___atomic_fence_order(4);
           ___VOLATILE ___WORD *___scp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[9], ___tVECTOR));
           ___RESULT = (___INT(___atomic_word_load(___scp, 0)) > 0) ? ___FIX(1) : ___FIX(0);
         }
       }
     }"
    bc val)
   -1))

;; Lock-free per-slot seqlock single-item subscriber read:
;; returns payload, `#!eof` iff closed and drained, `empty-tag` iff open & caught up,
;; or `retry-tag` if 8 consecutive overwrite retries occurred (caller uses locked fallback).
(define (%fbc-try-read-lf-c! sub empty-tag retry-tag)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___sf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___bc = ___sf[1];
     ___WORD *___bf = ___BODY_AS(___bc, ___tSTRUCTURE);
     ___WORD ___cap  = ___INT(___bf[3]);
     ___WORD ___mask = ___INT(___bf[4]);
     ___SCMOBJ ___buf = ___bf[5];
     ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[6], ___tVECTOR));
     ___SCMOBJ ___seq = ___bf[11];
     ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
     ___WORD *___seq_p = ___BODY_AS(___seq, ___tVECTOR);
     ___SCMOBJ ___out = ___ARG3;
     int ___tries;
     for (___tries = 0; ___tries < 8; ___tries++) {
       ___WORD ___s = ___INT(___atomic_word_load(___stp, 1));
       ___WORD ___t = ___s >> 1;
       ___WORD ___oldest = (___t > ___cap) ? (___t - ___cap) : 0;
       ___WORD ___nxt = ___INT(___sf[2]);
       if (___nxt < ___oldest) {
         ___sf[3] = ___FIX(___INT(___sf[3]) + (___oldest - ___nxt));
         ___nxt = ___oldest;
         ___sf[2] = ___FIX(___nxt);
       }
       if (___nxt >= ___t) {
         ___out = ((___s & 1) != 0) ? ___EOF : ___ARG2;
         break;
       }
       ___WORD ___idx = ___nxt & ___mask;
       ___WORD ___exp = (___nxt + 1) << 1;
       ___VOLATILE ___WORD *___sp = ___CAST(___VOLATILE ___WORD*, ___seq_p + ___idx);
       ___WORD ___sq1 = ___INT(___atomic_word_load(___sp, 1));
       if (___sq1 != ___exp) continue;
       ___SCMOBJ ___v = ___gc_atomic_slot_load(___buf_p + ___idx, 1);
       ___WORD ___sq2 = ___INT(___atomic_word_load(___sp, 1));
       if (___sq2 == ___exp) {
         ___sf[2] = ___FIX(___nxt + 1);
         ___out = ___v;
         break;
       }
     }
     ___RESULT = ___out;"
    sub empty-tag retry-tag)
   retry-tag))

;; Bounded SMP micro-spin before condvar parking for blocking `fiber-broadcast-recv!`:
;; only spins when `num_workers > 1` and the current worker has no runnable work in
;; `lifo` or `dq`, bailing immediately if work arrives or `bc.state` advances/closes.
(define (%fbc-spin-read-lf-c! sub ctx empty-tag retry-tag)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
     ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
     ___SCMOBJ ___out = ___ARG3;
     if (___INT(___sch_f[1]) > 1 && ___ctx_f[6] == ___FAL) {
       ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
       ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
       ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
       if (___INT(___atomic_word_load(___dt_p, 0)) <= ___INT(___atomic_word_load(___dh_p, 0))) {
         ___WORD *___sf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
         ___SCMOBJ ___bc = ___sf[1];
         ___WORD *___bf = ___BODY_AS(___bc, ___tSTRUCTURE);
         ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[6], ___tVECTOR));
         ___WORD ___nxt0 = ___INT(___sf[2]);
         int ___ready = 0;
         int ___sp;
         for (___sp = 0; ___sp < 48; ___sp++) {
           ___WORD ___pmax = (___sp < 4) ? (((___WORD)1) << ___sp) : 16;
           ___WORD ___p;
           for (___p = 0; ___p < ___pmax; ___p++) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
           }
           ___WORD ___s0 = ___INT(___atomic_word_load(___stp, 0));
           if ((___s0 >> 1) > ___nxt0 || (___s0 & 1) != 0) {
             ___ready = 1;
             break;
           }
           if (___ctx_f[6] != ___FAL ||
               ___INT(___atomic_word_load(___dt_p, 0)) > ___INT(___atomic_word_load(___dh_p, 0))) {
             break;
           }
         }
         if (___ready) {
           ___WORD ___cap  = ___INT(___bf[3]);
           ___WORD ___mask = ___INT(___bf[4]);
           ___SCMOBJ ___buf = ___bf[5];
           ___SCMOBJ ___seq = ___bf[11];
           ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
           ___WORD *___seq_p = ___BODY_AS(___seq, ___tVECTOR);
           ___out = ___ARG4;
           int ___tries;
           for (___tries = 0; ___tries < 8; ___tries++) {
             ___WORD ___s = ___INT(___atomic_word_load(___stp, 1));
             ___WORD ___t = ___s >> 1;
             ___WORD ___oldest = (___t > ___cap) ? (___t - ___cap) : 0;
             ___WORD ___nxt = ___INT(___sf[2]);
             if (___nxt < ___oldest) {
               ___sf[3] = ___FIX(___INT(___sf[3]) + (___oldest - ___nxt));
               ___nxt = ___oldest;
               ___sf[2] = ___FIX(___nxt);
             }
             if (___nxt >= ___t) {
               ___out = ((___s & 1) != 0) ? ___EOF : ___ARG3;
               break;
             }
             ___WORD ___idx = ___nxt & ___mask;
             ___WORD ___exp = (___nxt + 1) << 1;
             ___VOLATILE ___WORD *___seqp = ___CAST(___VOLATILE ___WORD*, ___seq_p + ___idx);
             ___WORD ___sq1 = ___INT(___atomic_word_load(___seqp, 1));
             if (___sq1 != ___exp) continue;
             ___SCMOBJ ___v = ___gc_atomic_slot_load(___buf_p + ___idx, 1);
             ___WORD ___sq2 = ___INT(___atomic_word_load(___seqp, 1));
             if (___sq2 == ___exp) {
               ___sf[2] = ___FIX(___nxt + 1);
               ___out = ___v;
               break;
             }
           }
         }
       }
     }
     ___RESULT = ___out;"
    sub ctx empty-tag retry-tag)
   empty-tag))

;; Lock-free per-slot seqlock batched subscriber drain into `vec[start..start+len)`.
;; Returns: 1..len (drained count), 0 (open & empty), -2 (closed & drained -> #!eof),
;; or -1 (concurrent overwrite retry budget hit -> caller uses locked fallback).
(define (%fbc-try-read-batch-lf-c! sub vec start len)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___sf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___bc = ___sf[1];
     ___WORD *___bf = ___BODY_AS(___bc, ___tSTRUCTURE);
     ___WORD ___cap  = ___INT(___bf[3]);
     ___WORD ___mask = ___INT(___bf[4]);
     ___SCMOBJ ___buf = ___bf[5];
     ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[6], ___tVECTOR));
     ___SCMOBJ ___seq = ___bf[11];
     ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
     ___WORD *___seq_p = ___BODY_AS(___seq, ___tVECTOR);
     ___SCMOBJ ___vec = ___ARG2;
     ___WORD *___vec_p = ___BODY_AS(___vec, ___tVECTOR);
     ___WORD ___start = ___INT(___ARG3);
     ___WORD ___len = ___INT(___ARG4);
     ___WORD ___out = -1;
     int ___tries;
     for (___tries = 0; ___tries < 8; ___tries++) {
       ___WORD ___s = ___INT(___atomic_word_load(___stp, 1));
       ___WORD ___t = ___s >> 1;
       ___WORD ___oldest = (___t > ___cap) ? (___t - ___cap) : 0;
       ___WORD ___nxt = ___INT(___sf[2]);
       if (___nxt < ___oldest) {
         ___sf[3] = ___FIX(___INT(___sf[3]) + (___oldest - ___nxt));
         ___nxt = ___oldest;
         ___sf[2] = ___FIX(___nxt);
       }
       if (___nxt >= ___t) {
         ___out = ((___s & 1) != 0) ? -2 : 0;
         break;
       }
       ___WORD ___avail = ___t - ___nxt;
       ___WORD ___take = (___avail < ___len) ? ___avail : ___len;
       ___WORD ___k = 0;
       int ___satb = (___ps->mem.satb_active_ != 0);
       while (___k < ___take) {
         ___WORD ___pos = ___nxt + ___k;
         ___WORD ___idx = ___pos & ___mask;
         ___WORD ___exp = (___pos + 1) << 1;
         ___VOLATILE ___WORD *___sp = ___CAST(___VOLATILE ___WORD*, ___seq_p + ___idx);
         ___WORD ___sq1 = ___INT(___atomic_word_load(___sp, 1));
         if (___sq1 != ___exp) break;
         ___SCMOBJ ___v = ___gc_atomic_slot_load(___buf_p + ___idx, 1);
         ___WORD ___sq2 = ___INT(___atomic_word_load(___sp, 1));
         if (___sq2 != ___exp) break;
         ___WORD *___dst = ___vec_p + ___start + ___k;
         if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___v)) {
           ___GC_WRITE_BARRIER(___ps, ___vec, ___dst, ___v);
         }
         ___WORD_STORE_RELAXED(___dst, ___v);
         ___k++;
       }
       if (___k > 0) {
         ___sf[2] = ___FIX(___nxt + ___k);
         ___out = ___k;
         break;
       }
     }
     ___RESULT = ___FIX(___out);"
    sub vec start len)
   -1))

;; Bounded SMP micro-spin before condvar parking for blocking `fiber-broadcast-recv-batch!`.
(define (%fbc-spin-read-batch-lf-c! sub ctx vec start len)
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
         ___WORD *___sf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
         ___SCMOBJ ___bc = ___sf[1];
         ___WORD *___bf = ___BODY_AS(___bc, ___tSTRUCTURE);
         ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[6], ___tVECTOR));
         ___WORD ___nxt0 = ___INT(___sf[2]);
         int ___ready = 0;
         int ___sp;
         for (___sp = 0; ___sp < 48; ___sp++) {
           ___WORD ___pmax = (___sp < 4) ? (((___WORD)1) << ___sp) : 16;
           ___WORD ___p;
           for (___p = 0; ___p < ___pmax; ___p++) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
           }
           ___WORD ___s0 = ___INT(___atomic_word_load(___stp, 0));
           if ((___s0 >> 1) > ___nxt0 || (___s0 & 1) != 0) {
             ___ready = 1;
             break;
           }
           if (___ctx_f[6] != ___FAL ||
               ___INT(___atomic_word_load(___dt_p, 0)) > ___INT(___atomic_word_load(___dh_p, 0))) {
             break;
           }
         }
         if (___ready) {
           ___WORD ___cap  = ___INT(___bf[3]);
           ___WORD ___mask = ___INT(___bf[4]);
           ___SCMOBJ ___buf = ___bf[5];
           ___SCMOBJ ___seq = ___bf[11];
           ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
           ___WORD *___seq_p = ___BODY_AS(___seq, ___tVECTOR);
           ___SCMOBJ ___vec = ___ARG3;
           ___WORD *___vec_p = ___BODY_AS(___vec, ___tVECTOR);
           ___WORD ___start = ___INT(___ARG4);
           ___WORD ___len = ___INT(___ARG5);
           ___out = -1;
           int ___tries;
           for (___tries = 0; ___tries < 8; ___tries++) {
             ___WORD ___s = ___INT(___atomic_word_load(___stp, 1));
             ___WORD ___t = ___s >> 1;
             ___WORD ___oldest = (___t > ___cap) ? (___t - ___cap) : 0;
             ___WORD ___nxt = ___INT(___sf[2]);
             if (___nxt < ___oldest) {
               ___sf[3] = ___FIX(___INT(___sf[3]) + (___oldest - ___nxt));
               ___nxt = ___oldest;
               ___sf[2] = ___FIX(___nxt);
             }
             if (___nxt >= ___t) {
               ___out = ((___s & 1) != 0) ? -2 : 0;
               break;
             }
             ___WORD ___avail = ___t - ___nxt;
             ___WORD ___take = (___avail < ___len) ? ___avail : ___len;
             ___WORD ___k = 0;
             int ___satb = (___ps->mem.satb_active_ != 0);
             while (___k < ___take) {
               ___WORD ___pos = ___nxt + ___k;
               ___WORD ___idx = ___pos & ___mask;
               ___WORD ___exp = (___pos + 1) << 1;
               ___VOLATILE ___WORD *___seqp = ___CAST(___VOLATILE ___WORD*, ___seq_p + ___idx);
               ___WORD ___sq1 = ___INT(___atomic_word_load(___seqp, 1));
               if (___sq1 != ___exp) break;
               ___SCMOBJ ___v = ___gc_atomic_slot_load(___buf_p + ___idx, 1);
               ___WORD ___sq2 = ___INT(___atomic_word_load(___seqp, 1));
               if (___sq2 != ___exp) break;
               ___WORD *___dst = ___vec_p + ___start + ___k;
               if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___v)) {
                 ___GC_WRITE_BARRIER(___ps, ___vec, ___dst, ___v);
               }
               ___WORD_STORE_RELAXED(___dst, ___v);
               ___k++;
             }
             if (___k > 0) {
               ___sf[2] = ___FIX(___nxt + ___k);
               ___out = ___k;
               break;
             }
           }
         }
       }
     }
     ___RESULT = ___FIX(___out);"
    sub ctx vec start len)
   0))

(define (%fbc-unlink-waiter! bc entry)
  (let ((slock (%fbc-sel-lock bc))
        (scnt (%fbc-sel-cnt bc)))
    (%spin-lock! slock)
    (let rm ((cur (%fbc-wait-q bc)) (prev #f))
      (cond
        ((null? cur) #!void)
        ((eq? (car cur) entry)
         (if prev
             (set-cdr! prev (cdr cur))
             (%fbc-wait-q-set! bc (cdr cur)))
         (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1)))
        (else (rm (cdr cur) cur))))
    (%spin-unlock! slock)))

;; Dekker lock-free fiber parker for broadcast subscribers: never acquires
;; `bc.mtx` on park or wake, eliminating producer-subscriber mutex convoys.
(define (%fbc-park-on-sched! ctx raw-k sub)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (bc (%fbcrx-bc sub))
         (nxt (%fbcrx-next sub))
         (slock (%fbc-sel-lock bc))
         (scnt (%fbc-sel-cnt bc))
         (st (%fbc-state bc))
         (parked? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! slock)
    (%fxatom-set-seq! scnt (fx+ (##vector-ref scnt 0) 1))
    (%seq-cst-fence!)
    (let ((s (%fxatom-load-seq st)))
      (if (or (fx> (fxarithmetic-shift-right s 1) nxt)
              (fx= (fxand s 1) 1))
          (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1))
          (begin
            (%fbc-wait-q-set! bc (cons fk (%fbc-wait-q bc)))
            (set! parked? #t))))
    (%spin-unlock! slock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #t)))))

(define (%fbc-park-cont! raw-k sub)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fbc-park-on-sched! ctx raw-k sub)))

(define (%fbc-park-timeout-on-sched! ctx raw-k args)
  (let* ((sub (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (bc (%fbcrx-bc sub))
         (nxt (%fbcrx-next sub))
         (slock (%fbc-sel-lock bc))
         (scnt (%fbc-sel-cnt bc))
         (st (%fbc-state bc))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (parked? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! slock)
    (%fxatom-set-seq! scnt (fx+ (##vector-ref scnt 0) 1))
    (%seq-cst-fence!)
    (let ((s (%fxatom-load-seq st)))
      (if (or (fx> (fxarithmetic-shift-right s 1) nxt)
              (fx= (fxand s 1) 1))
          (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1))
          (begin
            (%fbc-wait-q-set! bc (cons entry (%fbc-wait-q bc)))
            (set! parked? #t))))
    (%spin-unlock! slock)
    (if (not parked?)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #t))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (%fbc-unlink-waiter! bc entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (%fbc-park-timeout-cont! raw-k sub info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fbc-park-timeout-on-sched! ctx raw-k (cons sub info))))

(define (%fbc-wake-selects! bc)
  (let ((slock (%fbc-sel-lock bc))
        (sels '())
        (ws '()))
    (%spin-lock! slock)
    (set! sels (%fbc-sel-rx bc))
    (set! ws (%fbc-wait-q bc))
    (if (pair? sels) (%fbc-sel-rx-set! bc '()))
    (if (pair? ws) (%fbc-wait-q-set! bc '()))
    (%fxatom-set-seq! (%fbc-sel-cnt bc) 0)
    (%spin-unlock! slock)
    (if (pair? sels) (%wake-select-list! sels))
    (let wloop ((cur ws))
      (if (pair? cur)
          (let ((w (car cur)))
            (if (%fiber-k? w)
                (begin
                  (%fk-val-set! w #t)
                  (%wake-fk! w))
                (let ((c (%timed-entry-claim! w)))
                  (if (%fiber-k? c)
                      (begin
                        (%fk-val-set! c #t)
                        (%wake-fk! c)))))
            (wloop (cdr cur)))))))

(define (fiber-broadcast-closed? bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-closed?: expected fiber-broadcast" bc))
  (fx= (fxand (%fxatom-load-acq (%fbc-state bc)) 1) 1))

(define (fiber-broadcast-capacity bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-capacity: expected fiber-broadcast" bc))
  (%fbc-cap bc))

(define (fiber-broadcast-subscribe bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-subscribe: expected fiber-broadcast" bc))
  (let ((t (fxarithmetic-shift-right (%fxatom-load-acq (%fbc-state bc)) 1)))
    (%make-fiber-broadcast-receiver bc t 0)))

(define (fiber-broadcast-lagged-count sub)
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-lagged-count: expected fiber-broadcast-receiver" sub))
  (%fbcrx-lagged sub))

(define (fiber-broadcast-len sub)
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-len: expected fiber-broadcast-receiver" sub))
  (let* ((bc (%fbcrx-bc sub))
         (cap (%fbc-cap bc))
         (t (fxarithmetic-shift-right (%fxatom-load-acq (%fbc-state bc)) 1))
         (oldest (if (fx> t cap) (fx- t cap) 0))
         (nxt (%fbcrx-next sub))
         (clamped (if (fx< nxt oldest) oldest nxt)))
    (if (fx< clamped t) (fx- t clamped) 0)))

(define (fiber-broadcast-send! bc val)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-send!: expected fiber-broadcast" bc))
  (let ((st-rc (%fbc-send-fast-c! bc val)))
    (cond
      ((fx= st-rc 0) #!void)
      ((fx= st-rc 1)
       (%fbc-wake-selects! bc)
       #!void)
      ((fx= st-rc 2)
       (fiber-condvar-broadcast! (%fbc-cv bc))
       (%fmtx-unlock-fast! (%fbc-mtx bc))
       (%seq-cst-fence!)
       (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
           (%fbc-wake-selects! bc))
       #!void)
      ((fx= st-rc 3)
       (%fmtx-unlock-checked! (%fbc-mtx bc))
       (%seq-cst-fence!)
       (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
           (%fbc-wake-selects! bc))
       #!void)
      ((fx= st-rc -2)
       (error "fiber-broadcast-send!: broadcast is closed" bc))
      ((fx= st-rc -3)
       (%fmtx-unlock-checked! (%fbc-mtx bc))
       (error "fiber-broadcast-send!: broadcast is closed" bc))
      (else
       (let ((mtx (%fbc-mtx bc))
             (closed? #f))
         (fiber-mutex-lock! mtx)
         (let* ((st (%fbc-state bc))
                (s (%fxatom-load-rlx st)))
           (if (fx= (fxand s 1) 1)
               (set! closed? #t)
               (let ((t (fxarithmetic-shift-right s 1)))
                 (%fbc-write-slot-c! bc (fxand t (%fbc-mask bc)) t val)
                 (%fxatom-set-seq! st (fxarithmetic-shift-left (fx+ t 1) 1))
                 (if (fx> (%fbc-waiters bc) 0)
                     (fiber-condvar-broadcast! (%fbc-cv bc))))))
         (%fmtx-unlock-fast! mtx)
         (if closed?
             (error "fiber-broadcast-send!: broadcast is closed" bc))
         (%seq-cst-fence!)
         (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
             (%fbc-wake-selects! bc))
         #!void)))))

(define (fiber-broadcast-close! bc)
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-close!: expected fiber-broadcast" bc))
  (let ((mtx (%fbc-mtx bc))
        (did-close? #f))
    (%fmtx-lock-fast! mtx)
    (let* ((st (%fbc-state bc))
           (s (%fxatom-load-rlx st)))
      (if (fx= (fxand s 1) 0)
          (begin
            (%fxatom-set-seq! st (fxior s 1))
            (set! did-close? #t)
            (if (fx> (%fbc-waiters bc) 0)
                (fiber-condvar-broadcast! (%fbc-cv bc))))))
    (%fmtx-unlock-fast! mtx)
    (if did-close?
        (begin
          (%seq-cst-fence!)
          (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
              (%fbc-wake-selects! bc)))))
  #!void)

(define (fiber-broadcast-try-recv! sub #!optional (default #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-try-recv!: expected fiber-broadcast-receiver" sub))
  (let ((r (%fbc-try-read-lf-c! sub %FBC-EMPTY %FBC-RETRY)))
    (cond
      ((eq? r %FBC-EMPTY) default)
      ((not (eq? r %FBC-RETRY)) r)
      (else
       (let* ((bc (%fbcrx-bc sub))
              (st (%fbc-state bc))
              (mtx (%fbc-mtx bc))
              (cap (%fbc-cap bc))
              (mask (%fbc-mask bc))
              (buf (%fbc-buf bc))
              (out default))
         (%fmtx-lock-fast! mtx)
         (let* ((s (%fxatom-load-rlx st))
                (t (fxarithmetic-shift-right s 1))
                (oldest (if (fx> t cap) (fx- t cap) 0))
                (nxt (%fbcrx-next sub)))
           (if (fx< nxt oldest)
               (begin
                 (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
                 (set! nxt oldest)
                 (%fbcrx-next-set! sub nxt)))
           (cond
             ((fx< nxt t)
              (set! out (vector-ref buf (fxand nxt mask)))
              (%fbcrx-next-set! sub (fx+ nxt 1)))
             ((fx= (fxand s 1) 1)
              (set! out #!eof))))
         (%fmtx-unlock-fast! mtx)
         out)))))

(define (fiber-broadcast-recv! sub #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-recv!: expected fiber-broadcast-receiver" sub))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-broadcast-recv!: expected non-negative real timeout or #f" timeout-secs))
  (let ((r (%fbc-try-read-lf-c! sub %FBC-EMPTY %FBC-RETRY)))
    (cond
      ((and (not (eq? r %FBC-EMPTY)) (not (eq? r %FBC-RETRY)))
       r)
      ((and (eq? r %FBC-EMPTY) timeout-secs (= timeout-secs 0))
       timeout-val)
      (else
       (let ((w (%carrier-wctx)))
         (if (%worker-ctx? w)
             ;; Lock-free fiber path: zero bc.mtx on park or wake!
             (let ((bc (%fbcrx-bc sub))
                   (deadline (if (and timeout-secs (not (= timeout-secs 0)))
                                 (+ (real-time) timeout-secs)
                                 #f)))
               (let loop ((cur r))
                 (cond
                   ((and (not (eq? cur %FBC-EMPTY)) (not (eq? cur %FBC-RETRY)))
                    cur)
                   ((eq? cur %FBC-RETRY)
                    (let* ((mtx (%fbc-mtx bc))
                           (st (%fbc-state bc))
                           (cap (%fbc-cap bc))
                           (mask (%fbc-mask bc))
                           (buf (%fbc-buf bc))
                           (got? #f)
                           (val #f))
                      (%fmtx-lock-fast! mtx)
                      (let* ((s (%fxatom-load-rlx st))
                             (t (fxarithmetic-shift-right s 1))
                             (oldest (if (fx> t cap) (fx- t cap) 0))
                             (nxt (%fbcrx-next sub)))
                        (if (fx< nxt oldest)
                            (begin
                              (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
                              (set! nxt oldest)
                              (%fbcrx-next-set! sub nxt)))
                        (cond
                          ((fx< nxt t)
                           (set! val (vector-ref buf (fxand nxt mask)))
                           (%fbcrx-next-set! sub (fx+ nxt 1))
                           (set! got? #t))
                          ((fx= (fxand s 1) 1)
                           (set! val #!eof)
                           (set! got? #t))))
                      (%fmtx-unlock-fast! mtx)
                      (if got?
                          val
                          (if (and timeout-secs (= timeout-secs 0))
                              timeout-val
                              (loop %FBC-EMPTY)))))
                   (else
                    (let ((sr (%fbc-spin-read-lf-c! sub (%carrier-wctx) %FBC-EMPTY %FBC-RETRY)))
                      (cond
                        ((and (not (eq? sr %FBC-EMPTY)) (not (eq? sr %FBC-RETRY)))
                         sr)
                        ((eq? sr %FBC-RETRY)
                         (loop %FBC-RETRY))
                        (deadline
                         (if (<= (- deadline (real-time)) 0.0)
                             timeout-val
                             (let* ((entry (vector (%make-fxatom 0) #f #f))
                                    (tbox (cons #f #f))
                                    (info (vector entry deadline tbox))
                                    (res (##continuation-capture %fbc-park-timeout-cont! sub info)))
                               (if (car tbox)
                                   (begin
                                     (%timer-cancel! (car tbox))
                                     (set-car! tbox #f)))
                               (if (eq? res #t)
                                   (loop (%fbc-try-read-lf-c! sub %FBC-EMPTY %FBC-RETRY))
                                   (begin
                                     (%fbc-unlink-waiter! bc entry)
                                     timeout-val)))))
                        (else
                         (##continuation-capture %fbc-park-cont! sub)
                         (loop (%fbc-try-read-lf-c! sub %FBC-EMPTY %FBC-RETRY)))))))))
             ;; Non-fiber OS-thread fallback path
             (let* ((bc (%fbcrx-bc sub))
                    (mtx (%fbc-mtx bc))
                    (cv (%fbc-cv bc))
                    (cap (%fbc-cap bc))
                    (mask (%fbc-mask bc))
                    (buf (%fbc-buf bc))
                    (st (%fbc-state bc))
                    (got? #f)
                    (fast-val #f))
               (if (eq? r %FBC-RETRY)
                   (begin
                     (%fmtx-lock-fast! mtx)
                     (let* ((s (%fxatom-load-rlx st))
                            (t (fxarithmetic-shift-right s 1))
                            (oldest (if (fx> t cap) (fx- t cap) 0))
                            (nxt (%fbcrx-next sub)))
                       (if (fx< nxt oldest)
                           (begin
                             (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
                             (set! nxt oldest)
                             (%fbcrx-next-set! sub nxt)))
                       (cond
                         ((fx< nxt t)
                          (set! fast-val (vector-ref buf (fxand nxt mask)))
                          (%fbcrx-next-set! sub (fx+ nxt 1))
                          (set! got? #t))
                         ((fx= (fxand s 1) 1)
                          (set! fast-val #!eof)
                          (set! got? #t))))
                     (%fmtx-unlock-fast! mtx)))
               (cond
                 (got? fast-val)
                 ((and timeout-secs (= timeout-secs 0)) timeout-val)
                 (else
                  (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
                    (with-fiber-mutex
                     mtx
                     (lambda ()
                       (%fbc-waiters-set! bc (fx+ (%fbc-waiters bc) 1))
                       (with-finally
                        (lambda ()
                          (let loop ()
                            (let* ((s (%fxatom-load-rlx st))
                                   (t (fxarithmetic-shift-right s 1))
                                   (oldest (if (fx> t cap) (fx- t cap) 0))
                                   (nxt (%fbcrx-next sub)))
                              (if (fx< nxt oldest)
                                  (begin
                                    (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
                                    (set! nxt oldest)
                                    (%fbcrx-next-set! sub nxt)))
                              (cond
                                ((fx< nxt t)
                                 (let ((v (vector-ref buf (fxand nxt mask))))
                                   (%fbcrx-next-set! sub (fx+ nxt 1))
                                   v))
                                ((fx= (fxand s 1) 1)
                                 #!eof)
                                (deadline
                                 (let ((rem (- deadline (real-time))))
                                   (if (<= rem 0.0)
                                       timeout-val
                                       (begin
                                         (fiber-condvar-wait! cv mtx rem)
                                         (loop)))))
                                (else
                                 (fiber-condvar-wait! cv mtx)
                                 (loop))))))
                        (lambda ()
                          (%fbc-waiters-set! bc (fx- (%fbc-waiters bc) 1))))))))))))))))

;; Publish `len` items from `vec[start..start+len)` under a single lock
;; acquisition and single broadcast wakeup. Returns `len`.
(define (fiber-broadcast-send-batch! bc vec #!optional (start 0) (len #f))
  (if (not (fiber-broadcast? bc))
      (error "fiber-broadcast-send-batch!: expected fiber-broadcast" bc))
  (if (not (vector? vec))
      (error "fiber-broadcast-send-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (n (if len len (fx- vlen start))))
    (if (or (not (fixnum? start)) (fx< start 0)
            (not (fixnum? n)) (fx< n 0)
            (fx> (fx+ start n) vlen))
        (error "fiber-broadcast-send-batch!: invalid range" start n vlen))
    (let ((mtx (%fbc-mtx bc))
          (closed? #f))
      (%fmtx-lock-fast! mtx)
      (let* ((st (%fbc-state bc))
             (s (%fxatom-load-rlx st)))
        (if (fx= (fxand s 1) 1)
            (set! closed? #t)
            (if (fx> n 0)
                (let* ((t (fxarithmetic-shift-right s 1))
                       (cap (%fbc-cap bc))
                       (mask (%fbc-mask bc))
                       (i0 (if (fx> n cap) (fx- n cap) 0)))
                  (let copy ((i i0))
                    (if (fx< i n)
                        (begin
                          (%fbc-write-slot-c! bc
                                              (fxand (fx+ t i) mask)
                                              (fx+ t i)
                                              (vector-ref vec (fx+ start i)))
                          (copy (fx+ i 1)))))
                  (%fxatom-set-seq! st (fxarithmetic-shift-left (fx+ t n) 1))
                  (if (fx> (%fbc-waiters bc) 0)
                      (fiber-condvar-broadcast! (%fbc-cv bc)))))))
      (%fmtx-unlock-fast! mtx)
      (if closed?
          (error "fiber-broadcast-send-batch!: broadcast is closed" bc))
      (if (fx> n 0)
          (begin
            (%seq-cst-fence!)
            (if (fx> (%fxatom-load-rlx (%fbc-sel-cnt bc)) 0)
                (%fbc-wake-selects! bc))))
      n)))

;; Internal helper: drains up to `len` items into `vec[start..]` while holding
;; `(%fbc-mtx bc)`. Returns count `1..len`, `#!eof` iff closed and empty, or `0`.
(define (%fbc-drain-batch-locked! sub bc vec start len)
  (let* ((st (%fbc-state bc))
         (s (%fxatom-load-rlx st))
         (t (fxarithmetic-shift-right s 1))
         (cap (%fbc-cap bc))
         (oldest (if (fx> t cap) (fx- t cap) 0))
         (nxt (%fbcrx-next sub)))
    (if (fx< nxt oldest)
        (begin
          (%fbcrx-lagged-set! sub (fx+ (%fbcrx-lagged sub) (fx- oldest nxt)))
          (set! nxt oldest)
          (%fbcrx-next-set! sub nxt)))
    (let ((avail (fx- t nxt)))
      (cond
        ((fx> avail 0)
         (let ((take (if (fx< avail len) avail len))
               (buf (%fbc-buf bc))
               (mask (%fbc-mask bc)))
           (let copy ((i 0))
             (if (fx< i take)
                 (begin
                   (vector-set! vec (fx+ start i) (vector-ref buf (fxand (fx+ nxt i) mask)))
                   (copy (fx+ i 1)))))
           (%fbcrx-next-set! sub (fx+ nxt take))
           take))
        ((fx= (fxand s 1) 1)
         #!eof)
        (else 0)))))

;; Non-blocking batched receive into `vec[start..start+len)`. Lock-free per-slot
;; seqlock drain on the common path; falls back to locked drain only on retry.
(define (fiber-broadcast-try-recv-batch! sub vec #!optional (start 0) (len #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-try-recv-batch!: expected fiber-broadcast-receiver" sub))
  (if (not (vector? vec))
      (error "fiber-broadcast-try-recv-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (n (if len len (fx- vlen start))))
    (if (or (not (fixnum? start)) (fx< start 0)
            (not (fixnum? n)) (fx< n 0)
            (fx> (fx+ start n) vlen))
        (error "fiber-broadcast-try-recv-batch!: invalid range" start n vlen))
    (if (fx= n 0)
        0
        (let ((r (%fbc-try-read-batch-lf-c! sub vec start n)))
          (cond
            ((fx>= r 0) r)
            ((fx= r -2) #!eof)
            (else
             (let* ((bc (%fbcrx-bc sub))
                    (mtx (%fbc-mtx bc))
                    (res 0))
               (%fmtx-lock-fast! mtx)
               (set! res (%fbc-drain-batch-locked! sub bc vec start n))
               (%fmtx-unlock-fast! mtx)
               res)))))))

;; Blocking / timed batched receive into `vec[start..start+len)`: lock-free
;; per-slot seqlock drain on fast hit, bounded SMP micro-spin when open & empty,
;; parking under mutex/condvar only if still empty.
(define (fiber-broadcast-recv-batch! sub vec #!optional (start 0) (len #f) (timeout-secs #f))
  (if (not (fiber-broadcast-receiver? sub))
      (error "fiber-broadcast-recv-batch!: expected fiber-broadcast-receiver" sub))
  (if (not (vector? vec))
      (error "fiber-broadcast-recv-batch!: expected vector" vec))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-broadcast-recv-batch!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((vlen (vector-length vec))
         (n (if len len (fx- vlen start))))
    (if (or (not (fixnum? start)) (fx< start 0)
            (not (fixnum? n)) (fx< n 0)
            (fx> (fx+ start n) vlen))
        (error "fiber-broadcast-recv-batch!: invalid range" start n vlen))
    (if (fx= n 0)
        0
        (let ((r (%fbc-try-read-batch-lf-c! sub vec start n)))
          (cond
            ((fx> r 0) r)
            ((fx= r -2) #!eof)
            ((and (fx= r 0) timeout-secs (= timeout-secs 0)) 0)
            (else
             (let ((w (%carrier-wctx)))
               (if (%worker-ctx? w)
                   ;; Lock-free fiber path: zero bc.mtx on park or wake!
                   (let ((bc (%fbcrx-bc sub))
                         (deadline (if (and timeout-secs (not (= timeout-secs 0)))
                                       (+ (real-time) timeout-secs)
                                       #f)))
                     (let loop ((cur r))
                       (cond
                         ((fx> cur 0) cur)
                         ((fx= cur -2) #!eof)
                         ((fx= cur -1)
                          (let ((mtx (%fbc-mtx bc))
                                (res 0))
                            (%fmtx-lock-fast! mtx)
                            (set! res (%fbc-drain-batch-locked! sub bc vec start n))
                            (%fmtx-unlock-fast! mtx)
                            (if (not (eq? res 0))
                                res
                                (if (and timeout-secs (= timeout-secs 0))
                                    0
                                    (loop 0)))))
                         (else
                          (let ((sr (%fbc-spin-read-batch-lf-c! sub (%carrier-wctx) vec start n)))
                            (cond
                              ((fx> sr 0) sr)
                              ((fx= sr -2) #!eof)
                              ((fx= sr -1) (loop -1))
                              (deadline
                               (if (<= (- deadline (real-time)) 0.0)
                                   0
                                   (let* ((entry (vector (%make-fxatom 0) #f #f))
                                          (tbox (cons #f #f))
                                          (info (vector entry deadline tbox))
                                          (res (##continuation-capture %fbc-park-timeout-cont! sub info)))
                                     (if (car tbox)
                                         (begin
                                           (%timer-cancel! (car tbox))
                                           (set-car! tbox #f)))
                                     (if (eq? res #t)
                                         (loop (%fbc-try-read-batch-lf-c! sub vec start n))
                                         (begin
                                           (%fbc-unlink-waiter! bc entry)
                                           0)))))
                              (else
                               (##continuation-capture %fbc-park-cont! sub)
                               (loop (%fbc-try-read-batch-lf-c! sub vec start n)))))))))
                   ;; Non-fiber OS-thread fallback path
                   (let* ((bc (%fbcrx-bc sub))
                          (mtx (%fbc-mtx bc))
                          (cv (%fbc-cv bc))
                          (fast-res 0))
                     (if (fx= r -1)
                         (begin
                           (%fmtx-lock-fast! mtx)
                           (set! fast-res (%fbc-drain-batch-locked! sub bc vec start n))
                           (%fmtx-unlock-fast! mtx)))
                     (cond
                       ((not (eq? fast-res 0)) fast-res)
                       ((and timeout-secs (= timeout-secs 0)) 0)
                       (else
                        (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
                          (with-fiber-mutex
                           mtx
                           (lambda ()
                             (%fbc-waiters-set! bc (fx+ (%fbc-waiters bc) 1))
                             (with-finally
                              (lambda ()
                                (let loop ()
                                  (let ((res (%fbc-drain-batch-locked! sub bc vec start n)))
                                    (cond
                                      ((not (eq? res 0)) res)
                                      (deadline
                                       (let ((rem (- deadline (real-time))))
                                         (if (<= rem 0.0)
                                             0
                                             (begin
                                               (fiber-condvar-wait! cv mtx rem)
                                               (loop)))))
                                      (else
                                       (fiber-condvar-wait! cv mtx)
                                       (loop))))))
                              (lambda ()
                                (%fbc-waiters-set! bc (fx- (%fbc-waiters bc) 1))))))))))))))))))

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

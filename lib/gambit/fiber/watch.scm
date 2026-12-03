;;;============================================================================

;;; File: "watch.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Reactive Single-Value Watch Channel (fiber-watch)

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

;;;============================================================================

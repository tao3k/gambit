;;;============================================================================

;;; File: "oneshot.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Lock-Free Single-Word Event Notify (fiber-notify) & One-Shot Channel (fiber-oneshot)

;;;----------------------------------------------------------------------------
;;; Lock-Free Single-Word Permit-Storing Event Notify (fiber-notify)
;;;
;;; Single-word 3-state machine in `state` (128B-padded atomic fixnum):
;;;   0 = EMPTY    (no stored permit, no parked waiters)
;;;   1 = NOTIFIED (at most 1 stored permit, no parked waiters)
;;;   2 = WAITING  (no stored permit, >= 1 waiters queued in head/tail)
;;; Uncontended `fiber-notify-one!` and `fiber-notify-wait!` execute a single
;;; release/acquire CAS with zero spinlocks, zero seq_cst fences, and zero
;;; heap allocations; contended waits reuse the 5-state timer-safe entry
;;; protocol so timeout-vs-signal races never lose a permit or double-wake.

(define-type fiber-notify
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000016
  constructor: %make-fiber-notify
  predicate: fiber-notify?
  (state  %fnot-state)                   ;; 128B-padded fxatom: 0=EMPTY, 1=NOTIFIED, 2=WAITING
  (lock   %fnot-lock)                    ;; fxatom spinlock for waiter list & sel-rx
  (head   %fnot-head   %fnot-head-set!)  ;; FIFO head of (entry . next)
  (tail   %fnot-tail   %fnot-tail-set!)  ;; FIFO tail
  (sel-rx %fnot-sel-rx %fnot-sel-rx-set!));; list of 4-state fiber-select entries

(define (make-fiber-notify)
  (%make-fiber-notify (%make-padded-fxatom 0) (%make-fxatom 0) #f #f '()))

(define (fiber-notify-try-wait! n)
  (if (not (fiber-notify? n))
      (error "fiber-notify-try-wait!: expected fiber-notify" n))
  (%fnot-try-consume-c! n))

(define (%fnot-try-consume-c! n)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___RESULT = (___atomic_word_cas(___p, ___FIX(1), ___FIX(0), 1) == ___FIX(1))
                 ? ___TRU : ___FAL;"
    n)
   (fx= (%fxatom-cas-acq! (%fnot-state n) 1 0) 1)))

;; Bounded SMP idle TTAS micro-spin for `fiber-notify-wait!` before parking:
;; polls `state == 1` relaxed and attempts acquire CAS(1 -> 0) only when
;; `num_workers > 1` and current worker `lifo`/`dq` are empty.
(define (%fnot-spin-consume-c! n ctx)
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
         ___WORD *___nf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
         ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___nf[1], ___tVECTOR));
         int ___sp;
         for (___sp = 0; ___sp < 32; ___sp++) {
           if (___atomic_word_load(___p, 0) == ___FIX(1)) {
             if (___atomic_word_cas(___p, ___FIX(1), ___FIX(0), 1) == ___FIX(1)) {
               ___out = ___TRU;
               break;
             }
           }
           ___WORD ___pmax = (___sp < 4) ? (((___WORD)1) << ___sp) : 16;
           ___WORD ___i;
           for (___i = 0; ___i < ___pmax; ___i++) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
           }
           if (___ctx_f[6] != ___FAL ||
               ___INT(___atomic_word_load(___dt_p, 0)) > ___INT(___atomic_word_load(___dh_p, 0))) {
             break;
           }
         }
       }
     }
     ___RESULT = ___out;"
    n ctx)
   #f))

(define (%fnot-notify-one-fast-c! n)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___WORD ___cur = ___atomic_word_load(___p, 1);
     for (;;) {
       ___WORD ___s = ___INT(___cur);
       if (___s == 1) { ___RESULT = ___TRU; break; }
       if (___s == 2) { ___RESULT = ___FAL; break; }
       ___WORD ___old = ___atomic_word_cas(___p, ___FIX(0), ___FIX(1), 2);
       if (___old == ___FIX(0)) { ___RESULT = ___TRU; break; }
       ___cur = ___old;
     }"
    n)
   (let ((st (%fnot-state n)))
     (let loop ()
       (let ((s (%fxatom-load-acq st)))
         (cond
           ((fx= s 1) #t)
           ((fx= s 2) #f)
           ((fx= (%fxatom-cas-seq! st 0 1) 0) #t)
           (else (loop))))))))

;; Claims an entry without waking yet: returns %fiber-k if CAS 1->2 won,
;; 'early if CAS 0->3 won, or #f if already claimed/timed out.
(define (%fnot-claim-entry! entry)
  (%waiter-est-claim! (car entry) (cdr entry)))

(define (%fnot-unlink! n entry)
  (let ((lock (%fnot-lock n))
        (st (%fnot-state n)))
    (%spin-lock! lock)
    (let lp ((cur (%fnot-head n)) (prev #f))
      (cond
        ((not cur) #!void)
        ((eq? (car cur) entry)
         (let ((nxt (cdr cur)))
           (if prev
               (set-cdr! prev nxt)
               (%fnot-head-set! n nxt))
           (if (not nxt)
               (%fnot-tail-set! n prev))))
        (else (lp (cdr cur) cur))))
    (if (and (not (%fnot-head n))
             (null? (%fnot-sel-rx n))
             (fx= (%fxatom-load-acq st) 2))
        (%fxatom-set-seq! st 0))
    (%spin-unlock! lock)))

(define (fiber-notify-one! n)
  (if (not (fiber-notify? n))
      (error "fiber-notify-one!: expected fiber-notify" n))
  (if (not (%fnot-notify-one-fast-c! n))
      (let ((st (%fnot-state n))
            (lock (%fnot-lock n))
            (wfk #f)
            (claimed? #f)
            (sels '()))
        (%spin-lock! lock)
        (let pop-live ()
          (let ((h (%fnot-head n)))
            (if h
                (let ((nxt (cdr h))
                      (entry (car h)))
                  (%fnot-head-set! n nxt)
                  (if (not nxt) (%fnot-tail-set! n #f))
                  (let ((c (%fnot-claim-entry! entry)))
                    (if c
                        (begin
                          (set! claimed? #t)
                          (if (not (eq? c 'early)) (set! wfk c)))
                        (pop-live)))))))
        (if claimed?
            (%fxatom-set-seq! st (if (or (%fnot-head n) (pair? (%fnot-sel-rx n))) 2 0))
            (begin
              (set! sels (%fnot-sel-rx n))
              (if (pair? sels) (%fnot-sel-rx-set! n '()))
              (%fxatom-set-seq! st 1)))
        (%spin-unlock! lock)
        (if wfk
            (begin
              (%fk-val-set! wfk #t)
              (%wake-fk! wfk)))
        (let swake ((ss sels))
          (if (pair? ss)
              (begin
                (%ch-sel-wake-entry! (car ss))
                (swake (cdr ss)))))))
  #!void)

(define (fiber-notify-waiters! n)
  (if (not (fiber-notify? n))
      (error "fiber-notify-waiters!: expected fiber-notify" n))
  (if (fx= (%fxatom-load-acq (%fnot-state n)) 2)
      (let ((st (%fnot-state n))
            (lock (%fnot-lock n))
            (q #f)
            (sels '()))
        (%spin-lock! lock)
        (set! q (%fnot-head n))
        (%fnot-head-set! n #f)
        (%fnot-tail-set! n #f)
        (set! sels (%fnot-sel-rx n))
        (if (pair? sels) (%fnot-sel-rx-set! n '()))
        (if (fx= (%fxatom-load-acq st) 2)
            (%fxatom-set-seq! st (if (pair? sels) 1 0)))
        (%spin-unlock! lock)
        (let wake ((cur q))
          (if cur
              (begin
                (%cv-signal-entry! (car cur))
                (wake (cdr cur)))))
        (let swake ((ss sels))
          (if (pair? ss)
              (begin
                (%ch-sel-wake-entry! (car ss))
                (swake (cdr ss)))))))
  #!void)

(define (%fnot-park-on-sched! ctx raw-k args)
  (let* ((n (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (car info))
         (timer-info (cdr info))
         (est (car entry))
         (deadline (and timer-info (car timer-info)))
         (st (%fnot-state n))
         (lock (%fnot-lock n))
         (consumed? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (set-cdr! entry fk)
    (%spin-lock! lock)
    (let loop ()
      (let ((s (%fxatom-load-acq st)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! st 1 0) 1)
               (set! consumed? #t)
               (loop)))
          ((fx= s 0)
           (if (not (fx= (%fxatom-cas-seq! st 0 2) 0))
               (loop)))
          (else #!void))))
    (if consumed?
        (begin
          (%spin-unlock! lock)
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #t))
        (let ((cell (cons entry #f)))
          (let ((t (%fnot-tail n)))
            (if t
                (set-cdr! t cell)
                (%fnot-head-set! n cell))
            (%fnot-tail-set! n cell))
          (%spin-unlock! lock)
          (if deadline
              (set-cdr! timer-info
                        (%timer-schedule! (%wctx-sched ctx) deadline 'cv-timeout entry)))
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (if (and timer-info (cdr timer-info))
                      (begin
                        (%timer-cancel! (cdr timer-info))
                        (set-cdr! timer-info #f)))
                  (if (not (fx= prev 3))
                      (%fnot-unlink! n entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (%fnot-park-cont! raw-k n info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fnot-park-on-sched! ctx raw-k (cons n info))))

(define (fiber-notify-wait! n #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-notify? n))
      (error "fiber-notify-wait!: expected fiber-notify" n))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-notify-wait!: expected non-negative real timeout or #f" timeout-secs))
  (cond
    ((%fnot-try-consume-c! n) #t)
    ((and timeout-secs (= timeout-secs 0)) timeout-val)
    ((%worker-ctx? (%carrier-wctx))
     (if (%fnot-spin-consume-c! n (%carrier-wctx))
         #t
         (let* ((entry (cons (%make-fxatom 0) #f))
                (timer-info (if timeout-secs (cons (+ (real-time) timeout-secs) #f) #f))
                (info (cons entry timer-info))
                (signaled? (##continuation-capture %fnot-park-cont! n info)))
           (if (and timer-info (cdr timer-info))
               (begin
                 (%timer-cancel! (cdr timer-info))
                 (set-cdr! timer-info #f)))
           (if signaled?
               #t
               (begin
                 (%fnot-unlink! n entry)
                 timeout-val)))))
    (else
     (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
       (let loop ()
         (if (%fnot-try-consume-c! n)
             #t
             (if (and deadline (>= (real-time) deadline))
                 timeout-val
                 (begin
                   (thread-yield!)
                   (loop)))))))))

;;;----------------------------------------------------------------------------
;;; Lock-Free Single-Word One-Shot Channel (fiber-oneshot)
;;;
;;; Zero-ring, zero-spinlock single-producer / single-consumer one-shot channel.
;;; State encoding in word 0 of `slot` (word 1 holds parked %fiber-k or select entry):
;;;   0 = EMPTY, 1 = SENDING, 2 = SENT (val ready), 3 = PARKING,
;;;   4 = WAITING (waiter-fk published), 5 = HANDOFF_VAL,
;;;   6 = CLOSED (eof ready), 7 = HANDOFF_CLOSED, 8 = UNPARKING (timeout/select),
;;;   9 = SELECT_WAITING (4-state select entry published in word 1).

(define %OS-TIMEOUT (list 'os-timeout))

(define-type fiber-oneshot
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000001A
  constructor: %make-fiber-oneshot
  predicate: fiber-oneshot?
  (slot %fos-slot)              ;; 2-word vector: #(state waiter-fk)
  (val  %fos-val %fos-val-set!));; payload value when state == 2

(define (make-fiber-oneshot)
  (%make-fiber-oneshot (vector 0 #f) #f))

;; Returns #t if delivered (or placed into empty ctx.lifo), #f if already resolved/closed,
;; or %fiber-k if parked receiver needs Scheme-side wakeup.
(define (%oneshot-send-c! os val ctx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___svec = ___f[1];
     ___WORD *___sbase = ___BODY_AS(___svec, ___tVECTOR);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___sbase);
     ___WORD *___fk_p = ___sbase + 1;
     ___SCMOBJ ___out = ___FAL;
     for (;;) {
       ___WORD ___s = ___INT(___atomic_word_load(___st_p, 1));
       if (___s == 0) {
         if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___ARG2)) {
             ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[2], ___ARG2);
           }
           ___WORD_STORE_RELAXED(&___f[2], ___ARG2);
           ___atomic_word_store(___st_p, ___FIX(2), 2);
           ___out = ___TRU;
           break;
         }
       } else if (___s == 3 || ___s == 8) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else if (___s == 4) {
         if (___atomic_word_cas(___st_p, ___FIX(4), ___FIX(5), 3) == ___FIX(4)) {
           ___SCMOBJ ___fk = ___WORD_LOAD_RELAXED(___fk_p);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
             ___GC_WRITE_BARRIER(___ps, ___svec, ___fk_p, ___FAL);
           }
           ___WORD_STORE_RELAXED(___fk_p, ___FAL);
           ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___ARG2)) {
             ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[3], ___ARG2);
           }
           ___WORD_STORE_RELAXED(&___fk_f[3], ___ARG2);
           if (___ARG3 != ___FAL) {
             ___WORD *___ctx_f = ___BODY_AS(___ARG3, ___tSTRUCTURE);
             if (___ctx_f[1] == ___fk_f[5] && ___ctx_f[6] == ___FAL) {
               ___GC_WRITE_BARRIER(___ps, ___ARG3, &___ctx_f[6], ___fk);
               ___WORD_STORE_RELAXED(&___ctx_f[6], ___fk);
               if (___ctx_f[15] != ___FAL) {
                 ___GC_WRITE_BARRIER(___ps, ___ARG3, &___ctx_f[15], ___FAL);
                 ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
               }
               ___out = ___TRU;
               break;
             }
           }
           ___out = ___fk;
           break;
         }
       } else if (___s == 9) {
         if (___atomic_word_cas(___st_p, ___FIX(9), ___FIX(1), 3) == ___FIX(9)) {
           ___SCMOBJ ___sel = ___WORD_LOAD_RELAXED(___fk_p);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
             ___GC_WRITE_BARRIER(___ps, ___svec, ___fk_p, ___FAL);
           }
           ___WORD_STORE_RELAXED(___fk_p, ___FAL);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___ARG2)) {
             ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[2], ___ARG2);
           }
           ___WORD_STORE_RELAXED(&___f[2], ___ARG2);
           ___atomic_word_store(___st_p, ___FIX(2), 4);
           ___out = ___sel;
           break;
         }
       } else {
         ___out = ___FAL;
         break;
       }
     }
     ___RESULT = ___out;"
    os val ctx)
   (let ((svec (%fos-slot os)))
     (let loop ()
       (let ((s (%fxatom-load-acq svec)))
         (cond
           ((fx= s 0)
            (if (fx= (%fxatom-cas-seq! svec 0 1) 0)
                (begin
                  (%fos-val-set! os val)
                  (%fxatom-set-seq! svec 2)
                  #t)
                (loop)))
           ((or (fx= s 3) (fx= s 8)) (thread-yield!) (loop))
           ((fx= s 4)
            (if (fx= (%fxatom-cas-seq! svec 4 5) 4)
                (let ((fk (##vector-ref svec 1)))
                  (##vector-set! svec 1 #f)
                  (%fk-val-set! fk val)
                  fk)
                (loop)))
           ((fx= s 9)
            (if (fx= (%fxatom-cas-seq! svec 9 1) 9)
                (let ((sel (##vector-ref svec 1)))
                  (##vector-set! svec 1 #f)
                  (%fos-val-set! os val)
                  (%fxatom-set-seq! svec 2)
                  sel)
                (loop)))
           (else #f)))))))

;; Returns #t if closed cleanly from EMPTY, #f if already resolved/closed,
;; or %fiber-k if a parked receiver was claimed and must be woken with #!eof.
(define (%oneshot-close-c! os)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___svec = ___f[1];
     ___WORD *___sbase = ___BODY_AS(___svec, ___tVECTOR);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___sbase);
     ___WORD *___fk_p = ___sbase + 1;
     ___SCMOBJ ___out = ___FAL;
     for (;;) {
       ___WORD ___s = ___INT(___atomic_word_load(___st_p, 1));
       if (___s == 0) {
         if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(6), 2) == ___FIX(0)) {
           ___out = ___TRU;
           break;
         }
       } else if (___s == 3 || ___s == 8) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else if (___s == 4) {
         if (___atomic_word_cas(___st_p, ___FIX(4), ___FIX(7), 3) == ___FIX(4)) {
           ___SCMOBJ ___fk = ___WORD_LOAD_RELAXED(___fk_p);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
             ___GC_WRITE_BARRIER(___ps, ___svec, ___fk_p, ___FAL);
           }
           ___WORD_STORE_RELAXED(___fk_p, ___FAL);
           ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
             ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[3], ___EOF);
           }
           ___WORD_STORE_RELAXED(&___fk_f[3], ___EOF);
           ___out = ___fk;
           break;
         }
       } else if (___s == 9) {
         if (___atomic_word_cas(___st_p, ___FIX(9), ___FIX(8), 3) == ___FIX(9)) {
           ___SCMOBJ ___sel = ___WORD_LOAD_RELAXED(___fk_p);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
             ___GC_WRITE_BARRIER(___ps, ___svec, ___fk_p, ___FAL);
           }
           ___WORD_STORE_RELAXED(___fk_p, ___FAL);
           ___atomic_word_store(___st_p, ___FIX(6), 4);
           ___out = ___sel;
           break;
         }
       } else {
         ___out = ___FAL;
         break;
       }
     }
     ___RESULT = ___out;"
    os)
   (let ((svec (%fos-slot os)))
     (let loop ()
       (let ((s (%fxatom-load-acq svec)))
         (cond
           ((fx= s 0)
            (if (fx= (%fxatom-cas-seq! svec 0 6) 0) #t (loop)))
           ((or (fx= s 3) (fx= s 8)) (thread-yield!) (loop))
           ((fx= s 4)
            (if (fx= (%fxatom-cas-seq! svec 4 7) 4)
                (let ((fk (##vector-ref svec 1)))
                  (##vector-set! svec 1 #f)
                  (%fk-val-set! fk #!eof)
                  fk)
                (loop)))
           ((fx= s 9)
            (if (fx= (%fxatom-cas-seq! svec 9 8) 9)
                (let ((sel (##vector-ref svec 1)))
                  (##vector-set! svec 1 #f)
                  (%fxatom-set-seq! svec 6)
                  sel)
                (loop)))
           (else #f)))))))

;; Fast acquire read for try-recv / recv:
;; Returns payload (state==2), #!eof (state==6), `empty-tag` (state==0),
;; or `dup-tag` (state in {3,4,5,7}).
(define (%oneshot-recv-fast-c! os empty-tag dup-tag)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___SCMOBJ ___out = ___ARG2;
     for (;;) {
       ___WORD ___s = ___INT(___atomic_word_load(___st_p, 1));
       if (___s == 2) {
         ___out = ___f[2];
         break;
       } else if (___s == 6) {
         ___out = ___EOF;
         break;
       } else if (___s == 1 || ___s == 8) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else if (___s == 0) {
         ___out = ___ARG2;
         break;
       } else {
         ___out = ___ARG3;
         break;
       }
     }
     ___RESULT = ___out;"
    os empty-tag dup-tag)
   (let ((svec (%fos-slot os)))
     (let loop ()
       (let ((s (%fxatom-load-acq svec)))
         (cond
           ((fx= s 2) (%fos-val os))
           ((fx= s 6) #!eof)
           ((or (fx= s 1) (fx= s 8)) (thread-yield!) (loop))
           ((fx= s 0) empty-tag)
           (else dup-tag)))))))

;; Atomic receiver park CAS(0 -> 3 -> 4):
;;   0 = parked cleanly in WAITING(4)
;;   1 = already SENT(2)
;;   2 = already CLOSED(6)
;;   3 = duplicate receiver (state >= 3)
(define (%oneshot-park-c! os fk)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___svec = ___f[1];
     ___WORD *___sbase = ___BODY_AS(___svec, ___tVECTOR);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___sbase);
     ___WORD *___fk_p = ___sbase + 1;
     ___WORD ___out = 3;
     for (;;) {
       ___WORD ___s = ___INT(___atomic_word_load(___st_p, 1));
       if (___s == 0) {
         if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(3), 1) == ___FIX(0)) {
           ___GC_WRITE_BARRIER(___ps, ___svec, ___fk_p, ___ARG2);
           ___WORD_STORE_RELAXED(___fk_p, ___ARG2);
           ___atomic_word_store(___st_p, ___FIX(4), 2);
           ___out = 0;
           break;
         }
       } else if (___s == 1 || ___s == 8) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else if (___s == 2) {
         ___out = 1;
         break;
       } else if (___s == 6) {
         ___out = 2;
         break;
       } else {
         ___out = 3;
         break;
       }
     }
     ___RESULT = ___FIX(___out);"
    os fk)
   (let ((svec (%fos-slot os)))
     (let loop ()
       (let ((s (%fxatom-load-acq svec)))
         (cond
           ((fx= s 0)
            (if (fx= (%fxatom-cas-seq! svec 0 3) 0)
                (begin
                  (##vector-set! svec 1 fk)
                  (%fxatom-set-seq! svec 4)
                  0)
                (loop)))
           ((or (fx= s 1) (fx= s 8)) (thread-yield!) (loop))
           ((fx= s 2) 1)
           ((fx= s 6) 2)
           (else 3)))))))

(define (%oneshot-park-on-sched! ctx raw-k os)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (let ((st (%oneshot-park-c! os fk)))
      (cond
        ((fx= st 0)
         (%sched-switch-next! ctx))
        ((fx= st 1)
         (%free-fk! ctx fk)
         (if tc (%set-tc! tc))
         (%return-oneshot! raw-k (%fos-val os)))
        ((fx= st 2)
         (%free-fk! ctx fk)
         (if tc (%set-tc! tc))
         (%return-oneshot! raw-k #!eof))
        (else
         (%free-fk! ctx fk)
         (if tc (%set-tc! tc))
         (%return-oneshot! raw-k %CH-RETRY))))))

(define (%oneshot-park-cont! raw-k os)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %oneshot-park-on-sched! ctx raw-k os)))

;; Lock-free select registration CAS(0 -> 3 -> 9): publishes 4-state select
;; entry in slot[1] with seq_cst visibility so concurrent send!/close! wakes it.
(define (%oneshot-sel-register-c! os entry)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___svec = ___f[1];
     ___WORD *___sbase = ___BODY_AS(___svec, ___tVECTOR);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___sbase);
     ___WORD *___fk_p = ___sbase + 1;
     ___SCMOBJ ___out = ___FAL;
     for (;;) {
       ___WORD ___s = ___INT(___atomic_word_load(___st_p, 1));
       if (___s == 0) {
         if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(3), 1) == ___FIX(0)) {
           ___GC_WRITE_BARRIER(___ps, ___svec, ___fk_p, ___ARG2);
           ___WORD_STORE_RELAXED(___fk_p, ___ARG2);
           ___atomic_word_store(___st_p, ___FIX(9), 4);
           ___out = ___TRU;
           break;
         }
       } else if (___s == 1 || ___s == 3 || ___s == 8) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else {
         break;
       }
     }
     ___RESULT = ___out;"
    os entry)
   (let ((svec (%fos-slot os)))
     (let loop ()
       (let ((s (%fxatom-load-acq svec)))
         (cond
           ((fx= s 0)
            (if (fx= (%fxatom-cas-seq! svec 0 3) 0)
                (begin
                  (##vector-set! svec 1 entry)
                  (%fxatom-set-seq! svec 9)
                  #t)
                (loop)))
           ((or (fx= s 1) (fx= s 3) (fx= s 8)) (thread-yield!) (loop))
           (else #f)))))))

;; Lock-free select unregistration CAS(9 -> 8 -> 0): restores EMPTY(0) iff
;; slot[1] still holds `entry`, preserving SENT(2) / CLOSED(6) payloads intact.
(define (%oneshot-sel-unregister-c! os entry)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___svec = ___f[1];
     ___WORD *___sbase = ___BODY_AS(___svec, ___tVECTOR);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___sbase);
     ___WORD *___fk_p = ___sbase + 1;
     for (;;) {
       ___WORD ___s = ___INT(___atomic_word_load(___st_p, 1));
       if (___s == 9) {
         if (___atomic_word_cas(___st_p, ___FIX(9), ___FIX(8), 3) == ___FIX(9)) {
           if (___WORD_LOAD_RELAXED(___fk_p) == ___ARG2) {
             if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
               ___GC_WRITE_BARRIER(___ps, ___svec, ___fk_p, ___FAL);
             }
             ___WORD_STORE_RELAXED(___fk_p, ___FAL);
             ___atomic_word_store(___st_p, ___FIX(0), 4);
           } else {
             ___atomic_word_store(___st_p, ___FIX(9), 2);
           }
           break;
         }
       } else if (___s == 1 || ___s == 3 || ___s == 8) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else {
         break;
       }
     }
     ___RESULT = ___VOID;"
    os entry)
   (let ((svec (%fos-slot os)))
     (let loop ()
       (let ((s (%fxatom-load-acq svec)))
         (cond
           ((fx= s 9)
            (if (fx= (%fxatom-cas-seq! svec 9 8) 9)
                (if (eq? (##vector-ref svec 1) entry)
                    (begin
                      (##vector-set! svec 1 #f)
                      (%fxatom-set-seq! svec 0))
                    (%fxatom-set-seq! svec 9))
                (loop)))
           ((or (fx= s 1) (fx= s 3) (fx= s 8)) (thread-yield!) (loop))
           (else #!void)))))))

(define (fiber-oneshot-send! os val)
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-send!: expected fiber-oneshot" os))
  (let* ((raw-ctx (%carrier-wctx))
         (ctx (if (%worker-ctx? raw-ctx) raw-ctx #f))
         (r (%oneshot-send-c! os val ctx)))
    (cond
      ((eq? r #t) #t)
      ((not r) #f)
      ((pair? r)
       (%ch-sel-wake-entry! r)
       #t)
      (else
       (%wake-fk! r)
       #t))))

(define (fiber-oneshot-close! os)
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-close!: expected fiber-oneshot" os))
  (let ((r (%oneshot-close-c! os)))
    (cond
      ((eq? r #t) #t)
      ((not r) #f)
      ((pair? r)
       (%ch-sel-wake-entry! r)
       #t)
      (else
       (%wake-fk! r)
       #t))))

(define (fiber-oneshot-closed? os)
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-closed?: expected fiber-oneshot" os))
  (let ((s (%fxatom-load-acq (%fos-slot os))))
    (or (fx= s 6) (fx= s 7))))

(define (fiber-oneshot-ready? os)
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-ready?: expected fiber-oneshot" os))
  (let ((s (%fxatom-load-acq (%fos-slot os))))
    (or (fx= s 2) (fx= s 6))))

(define (fiber-oneshot-try-recv! os #!optional (default #f))
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-try-recv!: expected fiber-oneshot" os))
  (let ((v (%oneshot-recv-fast-c! os %CH-EMPTY %CH-RETRY)))
    (if (or (eq? v %CH-EMPTY) (eq? v %CH-RETRY))
        default
        v)))

(define (fiber-oneshot-recv! os)
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-recv!: expected fiber-oneshot" os))
  (let ((v (%oneshot-recv-fast-c! os %CH-EMPTY %CH-RETRY)))
    (cond
      ((eq? v %CH-EMPTY)
       (if (%worker-ctx? (%carrier-wctx))
           (let ((res (##continuation-capture %oneshot-park-cont! os)))
             (if (eq? res %CH-RETRY)
                 (error "fiber-oneshot-recv!: oneshot already has a receiver" os)
                 res))
           (let loop ()
             (thread-yield!)
             (let ((v2 (%oneshot-recv-fast-c! os %CH-EMPTY %CH-RETRY)))
               (cond
                 ((eq? v2 %CH-EMPTY) (loop))
                 ((eq? v2 %CH-RETRY)
                  (error "fiber-oneshot-recv!: oneshot already has a receiver" os))
                 (else v2))))))
      ((eq? v %CH-RETRY)
       (error "fiber-oneshot-recv!: oneshot already has a receiver" os))
      (else v))))

;; Lock-free timeout unpark CAS(4 -> 8 -> 0):
;; Returns `expected-fk` if claimed cleanly (and reverts oneshot to EMPTY(0)),
;; or #f if send!/close! already claimed WAITING(4) or oneshot is not parked.
(define (%oneshot-unpark-timeout-c! os expected-fk)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___svec = ___f[1];
     ___WORD *___sbase = ___BODY_AS(___svec, ___tVECTOR);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___sbase);
     ___WORD *___fk_p = ___sbase + 1;
     ___SCMOBJ ___out = ___FAL;
     for (;;) {
       ___WORD ___s = ___INT(___atomic_word_load(___st_p, 3));
       if (___s == 3) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else if (___s == 4) {
         if (___atomic_word_cas(___st_p, ___FIX(4), ___FIX(8), 3) == ___FIX(4)) {
           ___SCMOBJ ___cur = ___WORD_LOAD_RELAXED(___fk_p);
           if (___cur == ___ARG2) {
             if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
               ___GC_WRITE_BARRIER(___ps, ___svec, ___fk_p, ___FAL);
             }
             ___WORD_STORE_RELAXED(___fk_p, ___FAL);
             ___atomic_word_store(___st_p, ___FIX(0), 2);
             ___out = ___cur;
           } else {
             ___atomic_word_store(___st_p, ___FIX(4), 2);
           }
           break;
         }
       } else {
         break;
       }
     }
     ___RESULT = ___out;"
    os expected-fk)
   (let ((svec (%fos-slot os)))
     (let loop ()
       (let ((s (%fxatom-load-seq svec)))
         (cond
           ((fx= s 3) (thread-yield!) (loop))
           ((fx= s 4)
            (if (fx= (%fxatom-cas-seq! svec 4 8) 4)
                (let ((cur (##vector-ref svec 1)))
                  (if (eq? cur expected-fk)
                      (begin
                        (##vector-set! svec 1 #f)
                        (%fxatom-set-seq! svec 0)
                        cur)
                      (begin
                        (%fxatom-set-seq! svec 4)
                        #f)))
                (loop)))
           (else #f)))))))

;; Called from %timer-loop on 'oneshot-timeout with payload = #(os fk tstate).
(define (%oneshot-timeout-wake! payload)
  (let ((os (vector-ref payload 0))
        (fk (vector-ref payload 1))
        (tstate (vector-ref payload 2)))
    (%fxatom-set-seq! tstate 1)
    (let ((wfk (%oneshot-unpark-timeout-c! os fk)))
      (if wfk
          (begin
            (%fk-val-set! wfk %OS-TIMEOUT)
            (%wake-fk! wfk))))))

;; Dekker timed park continuation: arms timer first, transitions 0->3->4, then
;; re-checks tstate with seq_cst fence so early timer firing is never lost.
(define (%oneshot-park-timeout-on-sched! ctx raw-k args)
  (let* ((os (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (deadline (vector-ref info 0))
         (tbox (vector-ref info 1))
         (tstate (%make-fxatom 0)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline
                                'oneshot-timeout (vector os fk tstate))))
      (set-car! tbox tn)
      (let ((st (%oneshot-park-c! os fk)))
        (cond
          ((fx= st 0)
           (%seq-cst-fence!)
           (if (fx= (%fxatom-load-seq tstate) 0)
               (%sched-switch-next! ctx)
               (let ((claimed (%oneshot-unpark-timeout-c! os fk)))
                 (if claimed
                     (begin
                       (%free-fk! ctx fk)
                       (if tc (%set-tc! tc))
                       (%return-oneshot! raw-k %OS-TIMEOUT))
                     (%sched-switch-next! ctx)))))
          ((fx= st 1)
           (%timer-cancel! tn)
           (set-car! tbox #f)
           (%free-fk! ctx fk)
           (if tc (%set-tc! tc))
           (%return-oneshot! raw-k (%fos-val os)))
          ((fx= st 2)
           (%timer-cancel! tn)
           (set-car! tbox #f)
           (%free-fk! ctx fk)
           (if tc (%set-tc! tc))
           (%return-oneshot! raw-k #!eof))
          (else
           (%timer-cancel! tn)
           (set-car! tbox #f)
           (%free-fk! ctx fk)
           (if tc (%set-tc! tc))
           (%return-oneshot! raw-k %CH-RETRY)))))))

(define (%oneshot-park-timeout-cont! raw-k os info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %oneshot-park-timeout-on-sched! ctx raw-k (cons os info))))

(define (fiber-oneshot-recv-timeout! os timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-oneshot? os))
      (error "fiber-oneshot-recv-timeout!: expected fiber-oneshot" os))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-oneshot-recv-timeout!: expected non-negative real timeout" timeout-secs))
  (let ((v (%oneshot-recv-fast-c! os %CH-EMPTY %CH-RETRY)))
    (cond
      ((eq? v %CH-EMPTY)
       (cond
         ((= timeout-secs 0) timeout-val)
         ((%worker-ctx? (%carrier-wctx))
          (let* ((tbox (cons #f #f))
                 (res (##continuation-capture
                       %oneshot-park-timeout-cont!
                       os (vector (+ (real-time) timeout-secs) tbox))))
            (if (car tbox)
                (begin
                  (%timer-cancel! (car tbox))
                  (set-car! tbox #f)))
            (cond
              ((eq? res %OS-TIMEOUT) timeout-val)
              ((eq? res %CH-RETRY)
               (error "fiber-oneshot-recv-timeout!: oneshot already has a receiver" os))
              (else res))))
         (else
          (let ((deadline (+ (real-time) timeout-secs)))
            (let loop ()
              (let ((v2 (%oneshot-recv-fast-c! os %CH-EMPTY %CH-RETRY)))
                (cond
                  ((eq? v2 %CH-EMPTY)
                   (if (>= (real-time) deadline)
                       timeout-val
                       (begin (thread-yield!) (loop))))
                  ((eq? v2 %CH-RETRY)
                   (error "fiber-oneshot-recv-timeout!: oneshot already has a receiver" os))
                  (else v2))))))))
      ((eq? v %CH-RETRY)
       (error "fiber-oneshot-recv-timeout!: oneshot already has a receiver" os))
      (else v))))

;;;============================================================================


;;;============================================================================

;;; File: "mutex.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Lock-Free Fiber Mutex (Waiter-Bit Fast Path, TTAS, & Timed Lock)

;;;----------------------------------------------------------------------------
;;; Lock-Free Fiber Mutex (Waiter-Bit-in-State Zero-seq_cst Fast Path + Handoff)
;;;
;;; Single-word state encoding in `locked`:
;;;   0 = FREE (unlocked, no waiters)
;;;   1 = LOCKED (locked, no waiters)
;;;   3 = LOCKED_WAITERS (locked, one or more waiters queued in wait-q)
;;; Uncontended lock is a single acquire CAS(0 -> 1); uncontended unlock is a
;;; single release CAS(1 -> 0) with zero seq_cst fences and zero extra cache lines.

(define-type fiber-mutex
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000A
  constructor: %make-fiber-mutex
  predicate: fiber-mutex?
  (locked %fmtx-locked)                          ;; 128B-padded fxatom: 0=FREE, 1=LOCKED, 3=LOCKED|WAITERS
  (lock   %fmtx-lock)                            ;; fxatom spinlock for waiter list
  (head   %fmtx-head   %fmtx-head-set!)          ;; FIFO list of %fiber-k or #(est fk #f)
  (tail   %fmtx-tail   %fmtx-tail-set!))

(define (make-fiber-mutex)
  (%make-fiber-mutex
   (%make-padded-fxatom 0)
   (%make-fxatom 0)
   #f
   #f))

(define (%fmtx-try-lock-c! mtx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___RESULT = (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(1), 1) == ___FIX(0))
                 ? ___TRU : ___FAL;"
    mtx)
   (fx= (%fxatom-cas-acq! (%fmtx-locked mtx) 0 1) 0)))

;; Single release CAS(1 -> 0):
;;   0 = unlocked cleanly (no waiters)
;;   1 = mutex was not locked (state == 0)
;;   2 = has waiters (state == 3); caller runs contended handoff under mtx.lock
(define (%fmtx-unlock-fast-c! mtx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___WORD ___old = ___INT(___atomic_word_cas(___st_p, ___FIX(1), ___FIX(0), 2));
     ___RESULT = (___old == 1) ? ___FIX(0) : ((___old == 0) ? ___FIX(1) : ___FIX(2));"
    mtx)
   (let ((old (%fxatom-cas-seq! (%fmtx-locked mtx) 1 0)))
     (cond
       ((fx= old 1) 0)
       ((fx= old 0) 1)
       (else 2)))))

(define (fiber-mutex-try-lock! mtx)
  (if (not (fiber-mutex? mtx))
      (error "fiber-mutex-try-lock!: expected fiber-mutex" mtx))
  (%fmtx-try-lock-c! mtx))

(define (fiber-mutex-locked? mtx)
  (if (not (fiber-mutex? mtx))
      (error "fiber-mutex-locked?: expected fiber-mutex" mtx))
  (not (fx= (%fxatom-load-acq (%fmtx-locked mtx)) 0)))

(define (%mtx-unlink-entry! mtx entry)
  (let ((lock (%fmtx-lock mtx))
        (locked (%fmtx-locked mtx)))
    (%spin-lock! lock)
    (let lp ((cur (%fmtx-head mtx)) (prev #f))
      (cond
        ((not cur) #!void)
        ((eq? (car cur) entry)
         (let ((nxt (cdr cur)))
           (if prev
               (set-cdr! prev nxt)
               (%fmtx-head-set! mtx nxt))
           (if (not nxt)
               (%fmtx-tail-set! mtx prev))))
        (else (lp (cdr cur) cur))))
    (if (not (%fmtx-head mtx))
        (%fxatom-cas-seq! locked 3 1))
    (%spin-unlock! lock)))

(define (%mtx-park-on-sched! ctx raw-k mtx)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (locked (%fmtx-locked mtx))
         (lock (%fmtx-lock mtx))
         (acquired? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (let loop ()
      (let ((s (%fxatom-load-acq locked)))
        (cond
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! locked 0 1) 0)
               (set! acquired? #t)
               (loop)))
          ((fx= s 1)
           (if (not (fx= (%fxatom-cas-seq! locked 1 3) 1))
               (loop)))
          (else #!void))))
    (if acquired?
        (begin
          (%spin-unlock! lock)
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #t))
        (let ((cell (cons fk #f))
              (t (%fmtx-tail mtx)))
          (if t
              (set-cdr! t cell)
              (%fmtx-head-set! mtx cell))
          (%fmtx-tail-set! mtx cell)
          (%spin-unlock! lock)
          (%sched-switch-next! ctx)))))

(define (%mtx-park-cont! raw-k mtx)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %mtx-park-on-sched! ctx raw-k mtx)))

(define (%mtx-park-timeout-on-sched! ctx raw-k args)
  (let* ((mtx (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (locked (%fmtx-locked mtx))
         (lock (%fmtx-lock mtx))
         (acquired? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (let loop ()
      (let ((s (%fxatom-load-acq locked)))
        (cond
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! locked 0 1) 0)
               (set! acquired? #t)
               (loop)))
          ((fx= s 1)
           (if (not (fx= (%fxatom-cas-seq! locked 1 3) 1))
               (loop)))
          (else #!void))))
    (if (not acquired?)
        (let ((cell (cons entry #f))
              (t (%fmtx-tail mtx)))
          (if t
              (set-cdr! t cell)
              (%fmtx-head-set! mtx cell))
          (%fmtx-tail-set! mtx cell)))
    (%spin-unlock! lock)
    (if acquired?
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
                  (if (fx= prev 3)
                      (begin (%spin-lock! lock) (%spin-unlock! lock))
                      (%mtx-unlink-entry! mtx entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (%mtx-park-timeout-cont! raw-k mtx info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %mtx-park-timeout-on-sched! ctx raw-k (cons mtx info))))

;; Bounded SMP idle TTAS micro-spin for fiber-mutex before continuation capture:
;; only spins when `num_workers > 1` and current worker `lifo`/`dq` are empty,
;; polling `locked == 0` relaxed before attempting acquire CAS(0 -> 1), and
;; bailing immediately if local work arrives.
(define (%fmtx-spin-lock-c! mtx ctx)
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
         ___WORD *___mf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
         ___VOLATILE ___WORD *___mp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___mf[1], ___tVECTOR));
         int ___sp;
         for (___sp = 0; ___sp < 16; ___sp++) {
           ___WORD ___cur = ___atomic_word_load(___mp, 0);
           if (___cur == ___FIX(3)) break; /* waiters queued: direct handoff in effect */
           if (___cur == ___FIX(0)) {
             if (___atomic_word_cas(___mp, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
               ___out = ___TRU;
               break;
             }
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
             break;
           }
         }
       }
     }
     ___RESULT = ___out;"
    mtx ctx)
   #f))

(define (fiber-mutex-lock! mtx)
  (if (not (fiber-mutex? mtx))
      (error "fiber-mutex-lock!: expected fiber-mutex" mtx))
  (if (%fmtx-try-lock-c! mtx)
      #t
      (let ((w (%carrier-wctx)))
        (if (%worker-ctx? w)
            (if (%fmtx-spin-lock-c! mtx w)
                #t
                (begin
                  (##continuation-capture %mtx-park-cont! mtx)
                  #t))
            (let loop ()
              (thread-yield!)
              (if (%fmtx-try-lock-c! mtx)
                  #t
                  (loop)))))))

(define (fiber-mutex-lock-timeout! mtx timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-mutex? mtx))
      (error "fiber-mutex-lock-timeout!: expected fiber-mutex" mtx))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-mutex-lock-timeout!: expected non-negative real timeout" timeout-secs))
  (cond
    ((%fmtx-try-lock-c! mtx) #t)
    ((= timeout-secs 0) timeout-val)
    ((%worker-ctx? (%carrier-wctx))
     (let* ((entry (vector (%make-fxatom 0) #f #f))
            (tbox (cons #f #f))
            (info (vector entry (%timer-deadline-us timeout-secs) tbox))
            (got? (##continuation-capture %mtx-park-timeout-cont! mtx info)))
       (if (car tbox)
           (begin
             (%timer-cancel! (car tbox))
             (set-car! tbox #f)))
       (if got?
           #t
           (begin
             (%mtx-unlink-entry! mtx entry)
             timeout-val))))
    (else
     (let ((deadline (+ (real-time) timeout-secs)))
       (let loop ()
         (if (%fmtx-try-lock-c! mtx)
             #t
             (if (>= (real-time) deadline)
                 timeout-val
                 (begin (thread-yield!) (loop)))))))))

(define (%fmtx-unlock-checked! mtx)
  (let ((st (%fmtx-unlock-fast-c! mtx)))
    (cond
      ((fx= st 0) #!void)
      ((fx= st 1) (error "fiber-mutex-unlock!: mutex not locked" mtx))
      (else
       ;; Contended path (state == 3): skip any timed-out entries and hand off
       ;; ownership directly to the next live waiter, or release cleanly to 0.
       (let ((locked (%fmtx-locked mtx))
             (lock (%fmtx-lock mtx))
             (wfk #f)
             (not-locked? #f))
         (%spin-lock! lock)
         (if (fx= (%fxatom-load-acq locked) 0)
             (set! not-locked? #t)
             (let ((handed? #f))
               (let lp ()
                 (let ((h (%fmtx-head mtx)))
                   (if h
                       (let ((item (car h))
                             (nxt (cdr h)))
                         (%fmtx-head-set! mtx nxt)
                         (if (not nxt) (%fmtx-tail-set! mtx #f))
                         (if (%fiber-k? item)
                             (begin
                               (set! wfk item)
                               (set! handed? #t))
                             (let ((c (%timed-entry-claim! item)))
                               (cond
                                 ((eq? c 'early)
                                  (set! handed? #t))
                                 ((%fiber-k? c)
                                  (set! wfk c)
                                  (set! handed? #t))
                                 (else (lp)))))))))
               (if handed?
                   (%fxatom-set-seq! locked (if (%fmtx-head mtx) 3 1))
                   (%fxatom-set-seq! locked 0))))
         (%spin-unlock! lock)
         (if not-locked?
             (error "fiber-mutex-unlock!: mutex not locked" mtx))
         (if wfk
             (begin
               (%fk-val-set! wfk #t)
               (%wake-fk! wfk)))
         #!void)))))

(define (fiber-mutex-unlock! mtx)
  (if (not (fiber-mutex? mtx))
      (error "fiber-mutex-unlock!: expected fiber-mutex" mtx))
  (%fmtx-unlock-checked! mtx))

(define (with-fiber-mutex mtx thunk)
  (if (not (fiber-mutex? mtx))
      (error "with-fiber-mutex: expected fiber-mutex" mtx))
  (if (not (procedure? thunk))
      (error "with-fiber-mutex: expected procedure" thunk))
  (if (not (%fmtx-try-lock-c! mtx))
      (fiber-mutex-lock! mtx))
  (%with-finally-1 thunk %fmtx-unlock-checked! mtx))

;;;============================================================================

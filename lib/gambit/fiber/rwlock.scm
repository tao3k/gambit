;;;============================================================================

;;; File: "rwlock.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Waiter-Bit Writer-Fair Fiber Read-Write Lock (fiber-rwlock)

;;;----------------------------------------------------------------------------
;;; Waiter-Bit-in-State Writer-Fair Fiber Read-Write Lock (fiber-rwlock)
;;;
;;; Single-word state encoding in `state` (128B-padded atomic fixnum):
;;;   word = (readers << 2) | (has_waiters << 1) | writer_locked
;;;     bit 0    : writer_locked (1 iff exclusive writer holds lock; readers==0)
;;;     bit 1    : has_waiters   (1 iff read-q or write-q may contain waiters)
;;;     bits 2.. : active reader count >= 0
;;; Writer-fairness: fast-path read acquire checks `(word & 3) == 0` in a single
;;; atomic load/CAS, blocking new readers whenever a writer is active OR waiting,
;;; while eliminating seq_cst fences and both extra waiter cache lines.

(define-type fiber-rwlock
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000C
  constructor: %make-fiber-rwlock
  predicate: fiber-rwlock?
  (state %frw-state)                          ;; 128B-padded fxatom: (readers<<2)|(has_waiters<<1)|writer
  (lock  %frw-lock)                           ;; fxatom spinlock for wait queues
  (rhead %frw-rhead %frw-rhead-set!)          ;; FIFO list of parked readers (%fiber-k or #(est fk #f))
  (rtail %frw-rtail %frw-rtail-set!)
  (whead %frw-whead %frw-whead-set!)          ;; FIFO list of parked writers (%fiber-k or #(est fk #f))
  (wtail %frw-wtail %frw-wtail-set!))

(define (make-fiber-rwlock)
  (%make-fiber-rwlock
   (%make-padded-fxatom 0)
   (%make-fxatom 0)
   #f
   #f
   #f
   #f))

(define (%frw-try-read-c! rw)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___WORD ___cur = ___atomic_word_load(___p, 1);
     for (;;) {
       ___WORD ___s = ___INT(___cur);
       if ((___s & 3) != 0) { ___RESULT = ___FAL; break; }
       ___WORD ___old = ___atomic_word_cas(___p, ___cur, ___FIX(___s + 4), 1);
       if (___old == ___cur) { ___RESULT = ___TRU; break; }
       ___cur = ___old;
     }"
    rw)
   (let ((state (%frw-state rw)))
     (let loop ()
       (let ((s (%fxatom-load-acq state)))
         (if (not (fx= (fxand s 3) 0))
             #f
             (if (fx= (%fxatom-cas-acq! state s (fx+ s 4)) s)
                 #t
                 (loop))))))))

(define (%frw-try-write-c! rw)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___RESULT = (___atomic_word_cas(___p, ___FIX(0), ___FIX(1), 1) == ___FIX(0))
                 ? ___TRU : ___FAL;"
    rw)
   (fx= (%fxatom-cas-acq! (%frw-state rw) 0 1) 0)))

;; Fast release CAS for read unlock:
;;   0 = unlocked cleanly (not last reader, or last reader with has_waiters == 0)
;;   1 = rwlock was not read-locked (readers == 0, i.e., s < 4)
;;   2 = last reader with has_waiters == 1 (s == 6); caller hands off under rw.lock
(define (%frw-read-unlock-fast-c! rw)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___WORD ___cur = ___atomic_word_load(___p, 0);
     for (;;) {
       ___WORD ___s = ___INT(___cur);
       if (___s < 4) { ___RESULT = ___FIX(1); break; }
       if (___s == 6) { ___RESULT = ___FIX(2); break; }
       ___WORD ___old = ___atomic_word_cas(___p, ___cur, ___FIX(___s - 4), 2);
       if (___old == ___cur) { ___RESULT = ___FIX(0); break; }
       ___cur = ___old;
     }"
    rw)
   (let ((state (%frw-state rw)))
     (let loop ()
       (let ((s (%fxatom-load-rlx state)))
         (cond
           ((fx< s 4) 1)
           ((fx= s 6) 2)
           ((fx= (%fxatom-cas-seq! state s (fx- s 4)) s) 0)
           (else (loop))))))))

;; Fast release CAS(1 -> 0) for write unlock:
;;   0 = unlocked cleanly (no waiters)
;;   1 = rwlock was not write-locked ((s & 1) == 0)
;;   2 = has waiters (s == 3); caller hands off under rw.lock
(define (%frw-write-unlock-fast-c! rw)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___WORD ___old = ___INT(___atomic_word_cas(___p, ___FIX(1), ___FIX(0), 2));
     ___RESULT = (___old == 1) ? ___FIX(0) : (((___old & 1) == 0) ? ___FIX(1) : ___FIX(2));"
    rw)
   (let ((old (%fxatom-cas-seq! (%frw-state rw) 1 0)))
     (cond
       ((fx= old 1) 0)
       ((fx= (fxand old 1) 0) 1)
       (else 2)))))

(define (fiber-rwlock-try-read-lock! rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-try-read-lock!: expected fiber-rwlock" rw))
  (%frw-try-read-c! rw))

(define (fiber-rwlock-try-write-lock! rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-try-write-lock!: expected fiber-rwlock" rw))
  (%frw-try-write-c! rw))

(define (fiber-rwlock-reader-count rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-reader-count: expected fiber-rwlock" rw))
  (fxarithmetic-shift-right (%fxatom-load-acq (%frw-state rw)) 2))

(define (fiber-rwlock-write-locked? rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-write-locked?: expected fiber-rwlock" rw))
  (not (fx= (fxand (%fxatom-load-acq (%frw-state rw)) 1) 0)))

(define (%rw-wake-list! wake-writer wake-readers)
  (if wake-writer
      (begin
        (%fk-val-set! wake-writer #t)
        (%wake-fk! wake-writer)))
  (let wake ((rs wake-readers))
    (if (pair? rs)
        (let ((rfk (car rs)))
          (%fk-val-set! rfk #t)
          (%wake-fk! rfk)
          (wake (cdr rs))))))

;; Must be called under rw.lock when exclusive ownership can be handed off
;; (last reader s==6 or writer s==3). Skips timed-out entries in write-q/read-q
;; and updates state atomically. Returns (cons wake-writer wake-readers).
(define (%rw-handoff-locked! rw)
  (let ((state (%frw-state rw))
        (wake-writer #f)
        (handed-writer? #f))
    (let wlp ()
      (let ((h (%frw-whead rw)))
        (if h
            (let ((item (car h))
                  (nxt (cdr h)))
              (%frw-whead-set! rw nxt)
              (if (not nxt) (%frw-wtail-set! rw #f))
              (if (%fiber-k? item)
                  (begin
                    (set! wake-writer item)
                    (set! handed-writer? #t))
                  (let ((c (%timed-entry-claim! item)))
                    (cond
                      ((eq? c 'early)
                       (set! handed-writer? #t))
                      ((%fiber-k? c)
                       (set! wake-writer c)
                       (set! handed-writer? #t))
                      (else (wlp)))))))))
    (if handed-writer?
        (begin
          (%fxatom-set-seq! state
            (if (or (%frw-whead rw) (%frw-rhead rw)) 3 1))
          (cons wake-writer '()))
        (let drain ((acc '()) (k 0))
          (let ((h (%frw-rhead rw)))
            (if h
                (let ((item (car h))
                      (nxt (cdr h)))
                  (%frw-rhead-set! rw nxt)
                  (if (not nxt) (%frw-rtail-set! rw #f))
                  (if (%fiber-k? item)
                      (drain (cons item acc) (fx+ k 1))
                      (let ((c (%timed-entry-claim! item)))
                        (cond
                          ((eq? c 'early)
                           (drain acc (fx+ k 1)))
                          ((%fiber-k? c)
                           (drain (cons c acc) (fx+ k 1)))
                          (else (drain acc k))))))
                (begin
                  (%fxatom-set-seq! state (fxarithmetic-shift-left k 2))
                  (cons #f acc))))))))

;; Unlinks a timed-out reader or writer entry under rw.lock. If the last queued
;; writer times out while no writer holds the lock and readers are queued behind
;; it, immediately cascade-grants all live queued readers!
(define (%rw-unlink-entry! rw write? entry)
  (let ((state (%frw-state rw))
        (lock (%frw-lock rw))
        (wake-readers '()))
    (%spin-lock! lock)
    (if write?
        (let lp ((cur (%frw-whead rw)) (prev #f))
          (cond
            ((not cur) #!void)
            ((eq? (car cur) entry)
             (let ((nxt (cdr cur)))
               (if prev
                   (set-cdr! prev nxt)
                   (%frw-whead-set! rw nxt))
               (if (not nxt)
                   (%frw-wtail-set! rw prev))))
            (else (lp (cdr cur) cur))))
        (let lp ((cur (%frw-rhead rw)) (prev #f))
          (cond
            ((not cur) #!void)
            ((eq? (car cur) entry)
             (let ((nxt (cdr cur)))
               (if prev
                   (set-cdr! prev nxt)
                   (%frw-rhead-set! rw nxt))
               (if (not nxt)
                   (%frw-rtail-set! rw prev))))
            (else (lp (cdr cur) cur)))))
    (let ((has-w (%frw-whead rw))
          (has-r (%frw-rhead rw)))
      (cond
        ((and write? (not has-w) has-r
              (fx= (fxand (%fxatom-load-acq state) 1) 0))
         (let drain ((acc '()) (k 0))
           (let ((h (%frw-rhead rw)))
             (if h
                 (let ((item (car h))
                       (nxt (cdr h)))
                   (%frw-rhead-set! rw nxt)
                   (if (not nxt) (%frw-rtail-set! rw #f))
                   (if (%fiber-k? item)
                       (drain (cons item acc) (fx+ k 1))
                       (let ((c (%timed-entry-claim! item)))
                         (cond
                           ((eq? c 'early) (drain acc (fx+ k 1)))
                           ((%fiber-k? c) (drain (cons c acc) (fx+ k 1)))
                           (else (drain acc k))))))
                 (let ((delta (fxarithmetic-shift-left k 2)))
                   (set! wake-readers acc)
                   (let clp ()
                     (let* ((s (%fxatom-load-acq state))
                            (nxt (fx+ (fxand s -3) delta)))
                       (if (not (fx= (%fxatom-cas-seq! state s nxt) s))
                           (clp)))))))))
        ((and (not has-w) (not has-r))
         (let clp ()
           (let ((s (%fxatom-load-acq state)))
             (if (not (fx= (fxand s 2) 0))
                 (if (not (fx= (%fxatom-cas-seq! state s (fxand s -3)) s))
                     (clp))))))))
    (%spin-unlock! lock)
    (if (pair? wake-readers)
        (%rw-wake-list! #f wake-readers))))

(define (%rw-read-park-on-sched! ctx raw-k rw)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (%frw-state rw))
         (lock (%frw-lock rw))
         (acquired? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((and (fx= (fxand s 1) 0) (not (%frw-whead rw)))
           (if (fx= (%fxatom-cas-seq! state s (fx+ s 4)) s)
               (set! acquired? #t)
               (loop)))
          ((fx= (fxand s 2) 0)
           (if (not (fx= (%fxatom-cas-seq! state s (fxior s 2)) s))
               (loop)))
          (else #!void))))
    (if acquired?
        (begin
          (%spin-unlock! lock)
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #t))
        (let ((cell (cons fk #f))
              (t (%frw-rtail rw)))
          (if t
              (set-cdr! t cell)
              (%frw-rhead-set! rw cell))
          (%frw-rtail-set! rw cell)
          (%spin-unlock! lock)
          (%sched-switch-next! ctx)))))

(define (%rw-read-park-cont! raw-k rw)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %rw-read-park-on-sched! ctx raw-k rw)))

(define (%rw-read-park-timeout-on-sched! ctx raw-k args)
  (let* ((rw (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (state (%frw-state rw))
         (lock (%frw-lock rw))
         (acquired? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((and (fx= (fxand s 1) 0) (not (%frw-whead rw)))
           (if (fx= (%fxatom-cas-seq! state s (fx+ s 4)) s)
               (set! acquired? #t)
               (loop)))
          ((fx= (fxand s 2) 0)
           (if (not (fx= (%fxatom-cas-seq! state s (fxior s 2)) s))
               (loop)))
          (else #!void))))
    (if (not acquired?)
        (let ((cell (cons entry #f))
              (t (%frw-rtail rw)))
          (if t
              (set-cdr! t cell)
              (%frw-rhead-set! rw cell))
          (%frw-rtail-set! rw cell)))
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
                      (%rw-unlink-entry! rw #f entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (%rw-read-park-timeout-cont! raw-k rw info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %rw-read-park-timeout-on-sched! ctx raw-k (cons rw info))))

(define (%rw-write-park-on-sched! ctx raw-k rw)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (%frw-state rw))
         (lock (%frw-lock rw))
         (acquired? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! state 0 1) 0)
               (set! acquired? #t)
               (loop)))
          ((fx= s 2)
           (let ((next (if (and (not (%frw-whead rw)) (not (%frw-rhead rw))) 1 3)))
             (if (fx= (%fxatom-cas-seq! state 2 next) 2)
                 (set! acquired? #t)
                 (loop))))
          ((fx= (fxand s 2) 0)
           (if (not (fx= (%fxatom-cas-seq! state s (fxior s 2)) s))
               (loop)))
          (else #!void))))
    (if acquired?
        (begin
          (%spin-unlock! lock)
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k #t))
        (let ((cell (cons fk #f))
              (t (%frw-wtail rw)))
          (if t
              (set-cdr! t cell)
              (%frw-whead-set! rw cell))
          (%frw-wtail-set! rw cell)
          (%spin-unlock! lock)
          (%sched-switch-next! ctx)))))

(define (%rw-write-park-cont! raw-k rw)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %rw-write-park-on-sched! ctx raw-k rw)))

(define (%rw-write-park-timeout-on-sched! ctx raw-k args)
  (let* ((rw (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (state (%frw-state rw))
         (lock (%frw-lock rw))
         (acquired? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! state 0 1) 0)
               (set! acquired? #t)
               (loop)))
          ((fx= s 2)
           (let ((next (if (and (not (%frw-whead rw)) (not (%frw-rhead rw))) 1 3)))
             (if (fx= (%fxatom-cas-seq! state 2 next) 2)
                 (set! acquired? #t)
                 (loop))))
          ((fx= (fxand s 2) 0)
           (if (not (fx= (%fxatom-cas-seq! state s (fxior s 2)) s))
               (loop)))
          (else #!void))))
    (if (not acquired?)
        (let ((cell (cons entry #f))
              (t (%frw-wtail rw)))
          (if t
              (set-cdr! t cell)
              (%frw-whead-set! rw cell))
          (%frw-wtail-set! rw cell)))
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
                      (%rw-unlink-entry! rw #t entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (%rw-write-park-timeout-cont! raw-k rw info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %rw-write-park-timeout-on-sched! ctx raw-k (cons rw info))))

(define (fiber-rwlock-read-lock! rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-read-lock!: expected fiber-rwlock" rw))
  (if (%frw-try-read-c! rw)
      #t
      (if (%worker-ctx? (%carrier-wctx))
          (begin
            (##continuation-capture %rw-read-park-cont! rw)
            #t)
          (let loop ()
            (thread-yield!)
            (if (%frw-try-read-c! rw)
                #t
                (loop))))))

(define (fiber-rwlock-read-lock-timeout! rw timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-read-lock-timeout!: expected fiber-rwlock" rw))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-rwlock-read-lock-timeout!: expected non-negative real timeout" timeout-secs))
  (cond
    ((%frw-try-read-c! rw) #t)
    ((= timeout-secs 0) timeout-val)
    ((%worker-ctx? (%carrier-wctx))
     (let* ((entry (vector (%make-fxatom 0) #f #f))
            (tbox (cons #f #f))
            (info (vector entry (%timer-deadline-us timeout-secs) tbox))
            (got? (##continuation-capture %rw-read-park-timeout-cont! rw info)))
       (if (car tbox)
           (begin
             (%timer-cancel! (car tbox))
             (set-car! tbox #f)))
       (if got?
           #t
           (begin
             (%rw-unlink-entry! rw #f entry)
             timeout-val))))
    (else
     (let ((deadline (+ (real-time) timeout-secs)))
       (let loop ()
         (if (%frw-try-read-c! rw)
             #t
             (if (>= (real-time) deadline)
                 timeout-val
                 (begin (thread-yield!) (loop)))))))))

(define (fiber-rwlock-write-lock! rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-write-lock!: expected fiber-rwlock" rw))
  (if (%frw-try-write-c! rw)
      #t
      (if (%worker-ctx? (%carrier-wctx))
          (begin
            (##continuation-capture %rw-write-park-cont! rw)
            #t)
          (let loop ()
            (thread-yield!)
            (if (%frw-try-write-c! rw)
                #t
                (loop))))))

(define (fiber-rwlock-write-lock-timeout! rw timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-write-lock-timeout!: expected fiber-rwlock" rw))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-rwlock-write-lock-timeout!: expected non-negative real timeout" timeout-secs))
  (cond
    ((%frw-try-write-c! rw) #t)
    ((= timeout-secs 0) timeout-val)
    ((%worker-ctx? (%carrier-wctx))
     (let* ((entry (vector (%make-fxatom 0) #f #f))
            (tbox (cons #f #f))
            (info (vector entry (%timer-deadline-us timeout-secs) tbox))
            (got? (##continuation-capture %rw-write-park-timeout-cont! rw info)))
       (if (car tbox)
           (begin
             (%timer-cancel! (car tbox))
             (set-car! tbox #f)))
       (if got?
           #t
           (begin
             (%rw-unlink-entry! rw #t entry)
             timeout-val))))
    (else
     (let ((deadline (+ (real-time) timeout-secs)))
       (let loop ()
         (if (%frw-try-write-c! rw)
             #t
             (if (>= (real-time) deadline)
                 timeout-val
                 (begin (thread-yield!) (loop)))))))))

(define (%frw-read-unlock-checked! rw)
  (let ((st (%frw-read-unlock-fast-c! rw)))
    (cond
      ((fx= st 0) #!void)
      ((fx= st 1) (error "fiber-rwlock-read-unlock!: rwlock not read-locked" rw))
      (else
       ;; Last reader with has_waiters == 1: direct ownership handoff under rw.lock
       (let ((state (%frw-state rw))
             (lock (%frw-lock rw))
             (wake-writer #f)
             (wake-readers '())
             (not-locked? #f))
         (%spin-lock! lock)
         (let loop ()
           (let ((s (%fxatom-load-acq state)))
             (cond
               ((fx< s 4)
                (set! not-locked? #t))
               ((fx>= s 8)
                (if (not (fx= (%fxatom-cas-seq! state s (fx- s 4)) s))
                    (loop)))
               ((fx= s 4)
                (if (not (fx= (%fxatom-cas-seq! state 4 0) 4))
                    (loop)))
               (else
                ;; s == 6: exclusive state transition under rw.lock
                (let ((w (%rw-handoff-locked! rw)))
                  (set! wake-writer (car w))
                  (set! wake-readers (cdr w)))))))
         (%spin-unlock! lock)
         (if not-locked?
             (error "fiber-rwlock-read-unlock!: rwlock not read-locked" rw))
         (%rw-wake-list! wake-writer wake-readers)
         #!void)))))

(define (fiber-rwlock-read-unlock! rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-read-unlock!: expected fiber-rwlock" rw))
  (%frw-read-unlock-checked! rw))

(define (%frw-write-unlock-checked! rw)
  (let ((st (%frw-write-unlock-fast-c! rw)))
    (cond
      ((fx= st 0) #!void)
      ((fx= st 1) (error "fiber-rwlock-write-unlock!: rwlock not write-locked" rw))
      (else
       ;; Contended write unlock (state == 3): direct handoff under rw.lock
       (let ((state (%frw-state rw))
             (lock (%frw-lock rw))
             (wake-writer #f)
             (wake-readers '())
             (not-locked? #f))
         (%spin-lock! lock)
         (let ((s (%fxatom-load-acq state)))
           (if (fx= (fxand s 1) 0)
               (set! not-locked? #t)
               (let ((w (%rw-handoff-locked! rw)))
                 (set! wake-writer (car w))
                 (set! wake-readers (cdr w)))))
         (%spin-unlock! lock)
         (if not-locked?
             (error "fiber-rwlock-write-unlock!: rwlock not write-locked" rw))
         (%rw-wake-list! wake-writer wake-readers)
         #!void)))))

(define (fiber-rwlock-write-unlock! rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-write-unlock!: expected fiber-rwlock" rw))
  (%frw-write-unlock-checked! rw))

(define (with-fiber-read-lock rw thunk)
  (if (not (fiber-rwlock? rw))
      (error "with-fiber-read-lock: expected fiber-rwlock" rw))
  (if (not (procedure? thunk))
      (error "with-fiber-read-lock: expected procedure" thunk))
  (if (not (%frw-try-read-c! rw))
      (fiber-rwlock-read-lock! rw))
  (%with-finally-1 thunk %frw-read-unlock-checked! rw))

(define (with-fiber-write-lock rw thunk)
  (if (not (fiber-rwlock? rw))
      (error "with-fiber-write-lock: expected fiber-rwlock" rw))
  (if (not (procedure? thunk))
      (error "with-fiber-write-lock: expected procedure" thunk))
  (if (not (%frw-try-write-c! rw))
      (fiber-rwlock-write-lock! rw))
  (%with-finally-1 thunk %frw-write-unlock-checked! rw))

;;;============================================================================

;;;============================================================================

;;; File: "semaphore.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Lock-Free Fiber Semaphore (Multi-Permit Waiter-Bit + Timed Acquire)

;;;----------------------------------------------------------------------------
;;; Waiter-Bit-in-State FIFO Multi-Permit Counting Fiber Semaphore
;;;
;;; Single-word state encoding in `permits` (128B-padded atomic fixnum):
;;;   word = (count << 2) | (closed << 1) | has_waiters
;;;     bit 0    : has_waiters (1 iff wait-q may contain parked fibers)
;;;     bit 1    : closed (1 iff `fiber-semaphore-close!` has been called)
;;;     bits 2.. : exposed available permit count >= 0 (always 0 while waiters queued or closed)
;;; Uncontended try-acquire(n) is an acquire CAS(w -> w - (n << 2)) for (w & 3)==0
;;; and w >= (n << 2); uncontended release(n) is a release CAS(w -> w + (n << 2))
;;; while (w & 3)==0, eliminating seq_cst fences. While waiters are queued, ungranted
;;; permits accumulate in `banked` under `sem.lock` and each parked %fiber-k stores
;;; its requested count in `%fk-val`, enforcing strict FIFO fairness with zero
;;; extra heap allocation and zero starvation of multi-permit waiters.

(define %FSEM-CLOSED (list 'fsem-closed))

(define-type fiber-semaphore
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000009
  constructor: %make-fiber-semaphore
  predicate: fiber-semaphore?
  (permits %fsem-permits)                    ;; C: inline atomic fixnum word; JS: boxed fxatom
  (p0 %fsem-p0) (p1 %fsem-p1) (p2 %fsem-p2) (p3 %fsem-p3)
  (p4 %fsem-p4) (p5 %fsem-p5) (p6 %fsem-p6) (p7 %fsem-p7)
  (p8 %fsem-p8) (p9 %fsem-p9) (p10 %fsem-p10) (p11 %fsem-p11)
  (p12 %fsem-p12) (p13 %fsem-p13) (p14 %fsem-p14)
  (lock    %fsem-lock)                       ;; fxatom spinlock for wait list & banked (128B-isolated)
  (head    %fsem-head   %fsem-head-set!)     ;; FIFO head of (item . next); item = %fiber-k or #(est need fk)
  (tail    %fsem-tail   %fsem-tail-set!)     ;; FIFO tail
  (banked  %fsem-banked %fsem-banked-set!))  ;; fixnum permits banked under lock while queue non-empty

(define (%fsem-perm-load-acq sem)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___p = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
     ___RESULT = __atomic_load_n(___p, __ATOMIC_ACQUIRE);"
    sem)
   (%fxatom-load-acq (%fsem-permits sem))))

(define (%fsem-perm-cas-seq! sem expected desired)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___p = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
     ___WORD ___exp = ___ARG2;
     __atomic_compare_exchange_n(___p, &___exp, ___ARG3, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
     ___RESULT = ___exp;"
    sem expected desired)
   (%fxatom-cas-seq! (%fsem-permits sem) expected desired)))

(define (%fsem-perm-set-seq! sem val)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___p = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
     __atomic_store_n(___p, ___ARG2, __ATOMIC_SEQ_CST);
     ___RESULT = ___VOID;"
    sem val)
   (%fxatom-set-seq! (%fsem-permits sem) val)))

(define (make-fiber-semaphore initial-permits)
  (if (or (not (fixnum? initial-permits)) (fx< initial-permits 0))
      (error "make-fiber-semaphore: expected non-negative fixnum" initial-permits))
  (let ((w (fxarithmetic-shift-left initial-permits 2)))
    (%make-fiber-semaphore
     (macro-if-c-compiled w (%make-fxatom w))
     #f #f #f #f #f #f #f #f #f #f #f #f #f #f #f
     (%make-fxatom 0)
     #f
     #f
     0)))

(define (fiber-semaphore-closed? sem)
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-closed?: expected fiber-semaphore" sem))
  (not (fx= (fxand (%fsem-perm-load-acq sem) 2) 0)))

(define (fiber-semaphore-available-permits sem)
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-available-permits: expected fiber-semaphore" sem))
  (let ((w (%fsem-perm-load-acq sem)))
    (if (fx= (fxand w 3) 0)
        (fxarithmetic-shift-right w 2)
        0)))

;; Single-atomic 3-way semaphore fast acquire (inline atomic permits slot +
;; shiftless tagged-fixnum CAS so uncontended acquires execute 1 pointer load + 1 CAS):
;;   2 = closed ((w & 2) != 0; checked before count == 0)
;;   1 = acquired (or count == 0 while open)
;;   0 = open but waiters queued ((w & 1) != 0), insufficient permits, or contention
(define (%fsem-try-acquire-status-c! sem count)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___p = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
     ___WORD ___need = ___ARG2 << 2;
     if (___need == 0) {
       ___WORD ___w0 = __atomic_load_n(___p, __ATOMIC_ACQUIRE);
       ___RESULT = ((___w0 & ___FIX(2)) != 0) ? ___FIX(2) : ___FIX(1);
     } else {
       ___WORD ___cur = __atomic_load_n(___p, __ATOMIC_RELAXED);
       ___SCMOBJ ___out = ___FIX(0);
       for (int ___i = 0; ___i < 64; ___i++) {
         if ((___cur & ___FIX(2)) != 0) { ___out = ___FIX(2); break; }
         if ((___cur & ___FIX(1)) != 0 || ___cur < ___need) { ___out = ___FIX(0); break; }
         if (__atomic_compare_exchange_n(___p, &___cur, ___cur - ___need, 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
           ___out = ___FIX(1); break;
         }
       }
       ___RESULT = ___out;
     }"
    sem count)
   (let ((perm (%fsem-permits sem))
         (need (fxarithmetic-shift-left count 2)))
     (let loop ()
       (let ((w (%fxatom-load-acq perm)))
         (cond
           ((not (fx= (fxand w 2) 0)) 2)
           ((fx= need 0) 1)
           ((or (not (fx= (fxand w 1) 0)) (fx< w need)) 0)
           ((fx= (%fxatom-cas-acq! perm w (fx- w need)) w) 1)
           (else (loop))))))))

(define (%fsem-try-acquire-c! sem count)
  (fx= (%fsem-try-acquire-status-c! sem count) 1))

(define (%fsem-release-fast-c! sem count)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___p = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
     ___WORD ___add = ___ARG2 << 2;
     ___WORD ___cur = __atomic_load_n(___p, __ATOMIC_RELAXED);
     ___SCMOBJ ___out = ___FAL;
     for (int ___i = 0; ___i < 64; ___i++) {
       if ((___cur & ___FIX(3)) != 0) break;
       if (__atomic_compare_exchange_n(___p, &___cur, ___cur + ___add, 1, __ATOMIC_RELEASE, __ATOMIC_RELAXED)) {
         ___out = ___TRU; break;
       }
     }
     ___RESULT = ___out;"
    sem count)
   (let ((perm (%fsem-permits sem))
         (add (fxarithmetic-shift-left count 2)))
     (let loop ()
       (let ((w (%fxatom-load-rlx perm)))
         (if (not (fx= (fxand w 3) 0))
             #f
             (if (fx= (%fxatom-cas-seq! perm w (fx+ w add)) w)
                 #t
                 (loop))))))))

;; Atomically steals all exposed permits from `sem.permits` while setting bit 0 (perm = 1).
;; Caller holds sem.lock. Returns stolen permit count >= 0, or `'closed` if closed.
(define (%fsem-steal-to-waitbit! sem)
  (let loop ()
    (let ((w (%fsem-perm-load-acq sem)))
      (cond
        ((not (fx= (fxand w 2) 0)) 'closed)
        ((fx= w 1) 0)
        ((fx= (%fsem-perm-cas-seq! sem w 1) w)
         (fxarithmetic-shift-right w 2))
        (else (loop))))))

(define (%fsem-try-acquire-js! sem count)
  (fx= (%fsem-try-acquire-status-c! sem count) 1))

(define (fiber-semaphore-try-acquire! sem #!optional (count 1))
  (##declare (not interrupts-enabled))
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-try-acquire!: expected fiber-semaphore" sem)
      (if (eq? count 1)
          (macro-if-c-compiled
           (##c-code
            "___WORD *___p = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
             ___WORD ___cur = __atomic_load_n(___p, __ATOMIC_RELAXED);
             ___SCMOBJ ___out = ___FAL;
             for (int ___i = 0; ___i < 64; ___i++) {
               if ((___cur & ___FIX(3)) != 0 || ___cur < ___FIX(4)) break;
               if (__atomic_compare_exchange_n(___p, &___cur, ___cur - ___FIX(4), 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
                 ___out = ___TRU; break;
               }
             }
             ___RESULT = ___out;"
            sem)
           (%fsem-try-acquire-js! sem 1))
          (if (or (not (fixnum? count)) (fx< count 0))
              (error "fiber-semaphore-try-acquire!: expected non-negative fixnum count" count)
              (macro-if-c-compiled
               (##c-code
                "___WORD *___p = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                 ___WORD ___need = ___ARG2 << 2;
                 if (___need == 0) {
                   ___WORD ___w0 = __atomic_load_n(___p, __ATOMIC_ACQUIRE);
                   ___RESULT = ((___w0 & ___FIX(2)) != 0) ? ___FAL : ___TRU;
                 } else {
                   ___WORD ___cur = __atomic_load_n(___p, __ATOMIC_RELAXED);
                   ___SCMOBJ ___out = ___FAL;
                   for (int ___i = 0; ___i < 64; ___i++) {
                     if ((___cur & ___FIX(3)) != 0 || ___cur < ___need) break;
                     if (__atomic_compare_exchange_n(___p, &___cur, ___cur - ___need, 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
                       ___out = ___TRU; break;
                     }
                   }
                   ___RESULT = ___out;
                 }"
                sem count)
               (%fsem-try-acquire-js! sem count))))))

;; Timed semaphore entry layout: #(est-fxatom need fk)
;;   est: 0=ARMING, 1=PARKED, 2=WOKEN, 3=EARLY_WOKEN, 4=TIMED_OUT
(define (%fsem-claim-entry! entry)
  (%waiter-est-claim! (vector-ref entry 0) (vector-ref entry 2)))

;; Called from %timer-loop on 'sem-timeout with payload = #(est need fk).
(define (%fsem-timeout-entry! entry)
  (%waiter-est-timeout! (vector-ref entry 0) (vector-ref entry 2) #f))

;; Strict FIFO multi-permit drain under sem.lock: skips already-timed-out
;; entries without consuming permits, grants live heads while avail >= need,
;; and flushes leftover permits back to exposed `perm` when queue empties.
;; Returns list of %fiber-k to wake outside sem.lock.
(define (%fsem-drain-locked! sem pool)
  (let ((woken '()))
    (let grant ((avail pool))
      (let ((h (%fsem-head sem)))
        (if (not h)
            (begin
              (%fsem-banked-set! sem 0)
              (%fsem-perm-set-seq! sem (fxarithmetic-shift-left avail 2))
              woken)
            (let ((item (car h))
                  (nxt (cdr h)))
              (if (%fiber-k? item)
                  (let ((need (%fk-val item)))
                    (if (fx>= avail need)
                        (begin
                          (%fsem-head-set! sem nxt)
                          (if (not nxt) (%fsem-tail-set! sem #f))
                          (set! woken (cons item woken))
                          (grant (fx- avail need)))
                        (begin
                          (%fsem-banked-set! sem avail)
                          woken)))
                  (let ((est (vector-ref item 0))
                        (need (vector-ref item 1)))
                    (if (fx>= (%fxatom-load-acq est) 2)
                        (begin
                          (%fsem-head-set! sem nxt)
                          (if (not nxt) (%fsem-tail-set! sem #f))
                          (grant avail))
                        (if (fx>= avail need)
                            (begin
                              (%fsem-head-set! sem nxt)
                              (if (not nxt) (%fsem-tail-set! sem #f))
                              (let ((c (%fsem-claim-entry! item)))
                                (cond
                                  ((not c)
                                   ;; Timer just timed out this head -> preserve avail
                                   (grant avail))
                                  ((eq? c 'early)
                                   (grant (fx- avail need)))
                                  (else
                                   (set! woken (cons c woken))
                                   (grant (fx- avail need))))))
                            (begin
                              (%fsem-banked-set! sem avail)
                              woken)))))))))))

;; Unlinks a timed-out entry under sem.lock and immediately runs FIFO cascade
;; drain so any queued successors blocked behind it receive banked permits.
(define (%fsem-unlink-and-cascade! sem entry)
  (let ((lock (%fsem-lock sem))
        (woken '()))
    (%spin-lock! lock)
    (let lp ((cur (%fsem-head sem)) (prev #f))
      (cond
        ((not cur) #!void)
        ((eq? (car cur) entry)
         (let ((nxt (cdr cur)))
           (if prev
               (set-cdr! prev nxt)
               (%fsem-head-set! sem nxt))
           (if (not nxt)
               (%fsem-tail-set! sem prev))))
        (else (lp (cdr cur) cur))))
    (let ((stolen (%fsem-steal-to-waitbit! sem)))
      (if (not (eq? stolen 'closed))
          (let ((pool (fx+ (%fsem-banked sem) stolen)))
            (set! woken (%fsem-drain-locked! sem pool)))))
    (%spin-unlock! lock)
    (let wake ((ws woken))
      (if (pair? ws)
          (let ((fk (car ws)))
            (%fk-val-set! fk #t)
            (%wake-fk! fk)
            (wake (cdr ws)))))))

(define (%sem-park-on-sched! ctx raw-k args)
  (let* ((sem (car args))
         (count (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%fsem-lock sem))
         (outcome #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (let ((stolen (%fsem-steal-to-waitbit! sem)))
      (if (eq? stolen 'closed)
          (set! outcome %FSEM-CLOSED)
          (let ((pool (fx+ (%fsem-banked sem) stolen)))
            (if (and (not (%fsem-head sem)) (fx>= pool count))
                (let ((rem (fx- pool count)))
                  (%fsem-banked-set! sem 0)
                  (%fsem-perm-set-seq! sem (fxarithmetic-shift-left rem 2))
                  (set! outcome #t))
                (let ((cell (cons fk #f))
                      (t (%fsem-tail sem)))
                  (%fsem-banked-set! sem pool)
                  (%fk-val-set! fk count)
                  (if t
                      (set-cdr! t cell)
                      (%fsem-head-set! sem cell))
                  (%fsem-tail-set! sem cell))))))
    (%spin-unlock! lock)
    (if outcome
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k outcome))
        (%sched-switch-next! ctx))))

(define (%sem-park-cont! raw-k sem count)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %sem-park-on-sched! ctx raw-k (cons sem count))))

(define (%sem-park-timeout-on-sched! ctx raw-k args)
  (let* ((sem (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (count (vector-ref info 0))
         (entry (vector-ref info 1))
         (deadline (vector-ref info 2))
         (tbox (vector-ref info 3))
         (est (vector-ref entry 0))
         (lock (%fsem-lock sem))
         (outcome 'park))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 2 fk)
    (%spin-lock! lock)
    (let ((stolen (%fsem-steal-to-waitbit! sem)))
      (if (eq? stolen 'closed)
          (set! outcome %FSEM-CLOSED)
          (let ((pool (fx+ (%fsem-banked sem) stolen)))
            (if (and (not (%fsem-head sem)) (fx>= pool count))
                (let ((rem (fx- pool count)))
                  (%fsem-banked-set! sem 0)
                  (%fsem-perm-set-seq! sem (fxarithmetic-shift-left rem 2))
                  (set! outcome #t))
                (let ((cell (cons entry #f))
                      (t (%fsem-tail sem)))
                  (%fsem-banked-set! sem pool)
                  (if t
                      (set-cdr! t cell)
                      (%fsem-head-set! sem cell))
                  (%fsem-tail-set! sem cell))))))
    (%spin-unlock! lock)
    (if (not (eq? outcome 'park))
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k outcome))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'sem-timeout entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (fx= prev 3)
                      (begin (%spin-lock! lock) (%spin-unlock! lock))
                      (%fsem-unlink-and-cascade! sem entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot!
                   raw-k
                   (cond
                     ((not (fx= prev 3)) #f)
                     ((fiber-semaphore-closed? sem) %FSEM-CLOSED)
                     (else #t))))))))))

(define (%sem-park-timeout-cont! raw-k sem info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %sem-park-timeout-on-sched! ctx raw-k (cons sem info))))

(define (%fsem-acquire-slow! sem count st)
  (cond
    ((fx= st 2)
     (error "fiber-semaphore-acquire!: semaphore is closed" sem))
    ((%worker-ctx? (%carrier-wctx))
     (let ((r (##continuation-capture %sem-park-cont! sem count)))
       (if (eq? r %FSEM-CLOSED)
           (error "fiber-semaphore-acquire!: semaphore is closed" sem)
           #t)))
    (else
     (let loop ()
       (thread-yield!)
       (let ((st2 (%fsem-try-acquire-status-c! sem count)))
         (cond
           ((fx= st2 1) #t)
           ((fx= st2 2)
            (error "fiber-semaphore-acquire!: semaphore is closed" sem))
           (else (loop))))))))

(define (%fsem-acquire-js! sem count)
  (let ((st (%fsem-try-acquire-status-c! sem count)))
    (if (fx= st 1) #t (%fsem-acquire-slow! sem count st))))

(define (fiber-semaphore-acquire! sem #!optional (count 1))
  (##declare (not interrupts-enabled))
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-acquire!: expected fiber-semaphore" sem)
      (if (eq? count 1)
          (macro-if-c-compiled
           (let ((st (##c-code
                      "___WORD *___p = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                       ___WORD ___cur = __atomic_load_n(___p, __ATOMIC_RELAXED);
                       ___SCMOBJ ___out = ___FIX(0);
                       for (int ___i = 0; ___i < 64; ___i++) {
                         if ((___cur & ___FIX(2)) != 0) { ___out = ___FIX(2); break; }
                         if ((___cur & ___FIX(1)) != 0 || ___cur < ___FIX(4)) break;
                         if (__atomic_compare_exchange_n(___p, &___cur, ___cur - ___FIX(4), 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
                           ___out = ___FIX(1); break;
                         }
                       }
                       ___RESULT = ___out;"
                      sem)))
             (if (fx= st 1) #t (%fsem-acquire-slow! sem 1 st)))
           (%fsem-acquire-js! sem 1))
          (if (or (not (fixnum? count)) (fx< count 0))
              (error "fiber-semaphore-acquire!: expected non-negative fixnum count" count)
              (macro-if-c-compiled
               (let ((st (##c-code
                          "___WORD *___p = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                           ___WORD ___need = ___ARG2 << 2;
                           if (___need == 0) {
                             ___WORD ___w0 = __atomic_load_n(___p, __ATOMIC_ACQUIRE);
                             ___RESULT = ((___w0 & ___FIX(2)) != 0) ? ___FIX(2) : ___FIX(1);
                           } else {
                             ___WORD ___cur = __atomic_load_n(___p, __ATOMIC_RELAXED);
                             ___SCMOBJ ___out = ___FIX(0);
                             for (int ___i = 0; ___i < 64; ___i++) {
                               if ((___cur & ___FIX(2)) != 0) { ___out = ___FIX(2); break; }
                               if ((___cur & ___FIX(1)) != 0 || ___cur < ___need) break;
                               if (__atomic_compare_exchange_n(___p, &___cur, ___cur - ___need, 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
                                 ___out = ___FIX(1); break;
                               }
                             }
                             ___RESULT = ___out;
                           }"
                          sem count)))
                 (if (fx= st 1) #t (%fsem-acquire-slow! sem count st)))
               (%fsem-acquire-js! sem count))))))

(define (fiber-semaphore-acquire-timeout! sem timeout-secs
                                          #!optional (count 1) (timeout-val #f))
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-acquire-timeout!: expected fiber-semaphore" sem))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-semaphore-acquire-timeout!: expected non-negative real timeout" timeout-secs))
  (if (or (not (fixnum? count)) (fx< count 0))
      (error "fiber-semaphore-acquire-timeout!: expected non-negative fixnum count" count))
  (let ((st (%fsem-try-acquire-status-c! sem count)))
    (cond
      ((fx= st 1) #t)
      ((fx= st 2) timeout-val)
      ((= timeout-secs 0) timeout-val)
      ((%worker-ctx? (%carrier-wctx))
       (let* ((entry (vector (%make-fxatom 0) count #f))
              (tbox (cons #f #f))
              (info (vector count entry (%timer-deadline-us timeout-secs) tbox))
              (got? (##continuation-capture %sem-park-timeout-cont! sem info)))
         (if (car tbox)
             (begin
               (%timer-cancel! (car tbox))
               (set-car! tbox #f)))
         (cond
           ((eq? got? #t) #t)
           ((eq? got? %FSEM-CLOSED) timeout-val)
           (else
            (%fsem-unlink-and-cascade! sem entry)
            timeout-val))))
      (else
       (let ((deadline (+ (real-time) timeout-secs)))
         (let loop ()
           (let ((st2 (%fsem-try-acquire-status-c! sem count)))
             (cond
               ((fx= st2 1) #t)
               ((fx= st2 2) timeout-val)
               ((>= (real-time) deadline) timeout-val)
               (else (thread-yield!) (loop))))))))))

(define (%fsem-release-1-checked! sem)
  (if (not (%fsem-release-fast-c! sem 1))
      (let ((lock (%fsem-lock sem))
            (woken '()))
        (%spin-lock! lock)
        (let ((stolen (%fsem-steal-to-waitbit! sem)))
          (if (not (eq? stolen 'closed))
              (let ((pool (fx+ (fx+ (%fsem-banked sem) stolen) 1)))
                (set! woken (%fsem-drain-locked! sem pool)))))
        (%spin-unlock! lock)
        (let wake ((ws woken))
          (if (pair? ws)
              (let ((fk (car ws)))
                (%fk-val-set! fk #t)
                (%wake-fk! fk)
                (wake (cdr ws)))))))
  #!void)

;; Contended or closed release slow path: FIFO multi-permit grant under sem.lock
(define (%fsem-release-slow! sem count)
  (let ((lock (%fsem-lock sem))
        (woken '()))
    (%spin-lock! lock)
    (let ((stolen (%fsem-steal-to-waitbit! sem)))
      (if (not (eq? stolen 'closed))
          (let ((pool (fx+ (fx+ (%fsem-banked sem) stolen) count)))
            (set! woken (%fsem-drain-locked! sem pool)))))
    (%spin-unlock! lock)
    (let wake ((ws woken))
      (if (pair? ws)
          (let ((fk (car ws)))
            (%fk-val-set! fk #t)
            (%wake-fk! fk)
            (wake (cdr ws))))))
  #!void)

(define (%fsem-release-js! sem count)
  (if (%fsem-release-fast-c! sem count) #!void (%fsem-release-slow! sem count)))

(define (fiber-semaphore-release! sem #!optional (count 1))
  (##declare (not interrupts-enabled))
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-release!: expected fiber-semaphore" sem)
      (if (eq? count 1)
          (macro-if-c-compiled
           (if (##c-code
                "___WORD *___p = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                 ___WORD ___cur = __atomic_load_n(___p, __ATOMIC_RELAXED);
                 ___SCMOBJ ___out = ___FAL;
                 for (int ___i = 0; ___i < 64; ___i++) {
                   if ((___cur & ___FIX(3)) != 0) break;
                   if (__atomic_compare_exchange_n(___p, &___cur, ___cur + ___FIX(4), 1, __ATOMIC_RELEASE, __ATOMIC_RELAXED)) {
                     ___out = ___TRU; break;
                   }
                 }
                 ___RESULT = ___out;"
                sem)
               #!void
               (%fsem-release-slow! sem 1))
           (%fsem-release-js! sem 1))
          (if (or (not (fixnum? count)) (fx< count 0))
              (error "fiber-semaphore-release!: expected non-negative fixnum count" count)
              (if (fx> count 0)
                  (macro-if-c-compiled
                   (if (##c-code
                        "___WORD *___p = &___BODY_AS(___ARG1, ___tSTRUCTURE)[1];
                         ___WORD ___add = ___ARG2 << 2;
                         ___WORD ___cur = __atomic_load_n(___p, __ATOMIC_RELAXED);
                         ___SCMOBJ ___out = ___FAL;
                         for (int ___i = 0; ___i < 64; ___i++) {
                           if ((___cur & ___FIX(3)) != 0) break;
                           if (__atomic_compare_exchange_n(___p, &___cur, ___cur + ___add, 1, __ATOMIC_RELEASE, __ATOMIC_RELAXED)) {
                             ___out = ___TRU; break;
                           }
                         }
                         ___RESULT = ___out;"
                        sem count)
                       #!void
                       (%fsem-release-slow! sem count))
                   (%fsem-release-js! sem count))
                  #!void)))))

;; Tokio-parity alias for adding permits to an open semaphore (safe no-op if closed).
(define (fiber-semaphore-add-permits! sem count)
  (fiber-semaphore-release! sem count))

;; Gracefully closes `sem`: blocks all future acquisitions, clears permits, and
;; wakes every currently parked waiter immediately with %FSEM-CLOSED.
(define (fiber-semaphore-close! sem)
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-close!: expected fiber-semaphore" sem))
  (let ((lock (%fsem-lock sem))
        (woken '()))
    (%spin-lock! lock)
    (%fsem-perm-set-seq! sem 2)
    (%fsem-banked-set! sem 0)
    (let ((h (%fsem-head sem)))
      (%fsem-head-set! sem #f)
      (%fsem-tail-set! sem #f)
      (let drain ((cur h))
        (if (pair? cur)
            (let ((item (car cur)))
              (if (%fiber-k? item)
                  (set! woken (cons item woken))
                  (let ((c (%fsem-claim-entry! item)))
                    (if (%fiber-k? c)
                        (set! woken (cons c woken)))))
              (drain (cdr cur))))))
    (%spin-unlock! lock)
    (%wake-waiter-list! woken %FSEM-CLOSED))
  #!void)

(define (with-fiber-semaphore sem thunk #!optional (count 1))
  (if (not (fiber-semaphore? sem))
      (error "with-fiber-semaphore: expected fiber-semaphore" sem))
  (if (not (procedure? thunk))
      (error "with-fiber-semaphore: expected procedure" thunk))
  (if (or (not (fixnum? count)) (fx< count 0))
      (error "with-fiber-semaphore: expected non-negative fixnum count" count))
  (if (not (fx= (%fsem-try-acquire-status-c! sem count) 1))
      (fiber-semaphore-acquire! sem count))
  (if (fx= count 1)
      (%with-finally-1 thunk %fsem-release-1-checked! sem)
      (with-finally thunk (lambda () (fiber-semaphore-release! sem count)))))

;;;============================================================================

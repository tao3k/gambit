;;;============================================================================

;;; File: "locks.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fiber Synchronization Locks & Rate Limiter:
;;;   - Waiter-Bit-in-State Counting Semaphore (fiber-semaphore)
;;;   - Waiter-Bit-in-State Binary Mutual Exclusion Lock (fiber-mutex)
;;;   - Waiter-Bit-in-State Writer-Fair Read-Write Lock (fiber-rwlock)
;;;   - Lazy Token-Bucket Rate Limiter (fiber-rate-limiter)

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
  (permits %fsem-permits)                    ;; 128B-padded fxatom: (count << 2) | (closed << 1) | has_waiters
  (lock    %fsem-lock)                       ;; fxatom spinlock for wait list & banked
  (head    %fsem-head   %fsem-head-set!)     ;; FIFO head of (item . next); item = %fiber-k or #(est need fk)
  (tail    %fsem-tail   %fsem-tail-set!)     ;; FIFO tail
  (banked  %fsem-banked %fsem-banked-set!))  ;; fixnum permits banked under lock while queue non-empty

(define (make-fiber-semaphore initial-permits)
  (if (or (not (fixnum? initial-permits)) (fx< initial-permits 0))
      (error "make-fiber-semaphore: expected non-negative fixnum" initial-permits))
  (%make-fiber-semaphore
   (%make-padded-fxatom (fxarithmetic-shift-left initial-permits 2))
   (%make-fxatom 0)
   #f
   #f
   0))

(define (fiber-semaphore-closed? sem)
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-closed?: expected fiber-semaphore" sem))
  (not (fx= (fxand (%fxatom-load-acq (%fsem-permits sem)) 2) 0)))

(define (fiber-semaphore-available-permits sem)
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-available-permits: expected fiber-semaphore" sem))
  (let ((w (%fxatom-load-acq (%fsem-permits sem))))
    (if (fx= (fxand w 3) 0)
        (fxarithmetic-shift-right w 2)
        0)))

;; Single-atomic 3-way semaphore fast acquire:
;;   2 = closed ((w & 2) != 0; checked before count == 0)
;;   1 = acquired (or count == 0 while open)
;;   0 = open but waiters queued ((w & 1) != 0) or insufficient permits
(define (%fsem-try-acquire-status-c! sem count)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___WORD ___need = ___INT(___ARG2) << 2;
     ___WORD ___cur = ___atomic_word_load(___p, 1);
     for (;;) {
       ___WORD ___w = ___INT(___cur);
       if ((___w & 2) != 0) { ___RESULT = ___FIX(2); break; }
       if (___need == 0) { ___RESULT = ___FIX(1); break; }
       if ((___w & 1) != 0 || ___w < ___need) { ___RESULT = ___FIX(0); break; }
       ___WORD ___old = ___atomic_word_cas(___p, ___cur, ___FIX(___w - ___need), 1);
       if (___old == ___cur) { ___RESULT = ___FIX(1); break; }
       ___cur = ___old;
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
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___WORD ___add = ___INT(___ARG2) << 2;
     ___WORD ___cur = ___atomic_word_load(___p, 0);
     for (;;) {
       ___WORD ___w = ___INT(___cur);
       if ((___w & 3) != 0) { ___RESULT = ___FAL; break; }
       ___WORD ___old = ___atomic_word_cas(___p, ___cur, ___FIX(___w + ___add), 2);
       if (___old == ___cur) { ___RESULT = ___TRU; break; }
       ___cur = ___old;
     }"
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

;; Atomically steals all exposed permits from `perm` while setting bit 0 (perm = 1).
;; Caller holds sem.lock. Returns stolen permit count >= 0, or `'closed` if closed.
(define (%fsem-steal-to-waitbit! perm)
  (let loop ()
    (let ((w (%fxatom-load-acq perm)))
      (cond
        ((not (fx= (fxand w 2) 0)) 'closed)
        ((fx= w 1) 0)
        ((fx= (%fxatom-cas-seq! perm w 1) w)
         (fxarithmetic-shift-right w 2))
        (else (loop))))))

(define (fiber-semaphore-try-acquire! sem #!optional (count 1))
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-try-acquire!: expected fiber-semaphore" sem))
  (if (or (not (fixnum? count)) (fx< count 0))
      (error "fiber-semaphore-try-acquire!: expected non-negative fixnum count" count))
  (fx= (%fsem-try-acquire-status-c! sem count) 1))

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
  (let ((perm (%fsem-permits sem))
        (woken '()))
    (let grant ((avail pool))
      (let ((h (%fsem-head sem)))
        (if (not h)
            (begin
              (%fsem-banked-set! sem 0)
              (%fxatom-set-seq! perm (fxarithmetic-shift-left avail 2))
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
  (let ((perm (%fsem-permits sem))
        (lock (%fsem-lock sem))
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
    (let ((stolen (%fsem-steal-to-waitbit! perm)))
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
         (perm (%fsem-permits sem))
         (lock (%fsem-lock sem))
         (outcome #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (let ((stolen (%fsem-steal-to-waitbit! perm)))
      (if (eq? stolen 'closed)
          (set! outcome %FSEM-CLOSED)
          (let ((pool (fx+ (%fsem-banked sem) stolen)))
            (if (and (not (%fsem-head sem)) (fx>= pool count))
                (let ((rem (fx- pool count)))
                  (%fsem-banked-set! sem 0)
                  (%fxatom-set-seq! perm (fxarithmetic-shift-left rem 2))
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
         (perm (%fsem-permits sem))
         (lock (%fsem-lock sem))
         (outcome 'park))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 2 fk)
    (%spin-lock! lock)
    (let ((stolen (%fsem-steal-to-waitbit! perm)))
      (if (eq? stolen 'closed)
          (set! outcome %FSEM-CLOSED)
          (let ((pool (fx+ (%fsem-banked sem) stolen)))
            (if (and (not (%fsem-head sem)) (fx>= pool count))
                (let ((rem (fx- pool count)))
                  (%fsem-banked-set! sem 0)
                  (%fxatom-set-seq! perm (fxarithmetic-shift-left rem 2))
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

(define (fiber-semaphore-acquire! sem #!optional (count 1))
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-acquire!: expected fiber-semaphore" sem))
  (if (or (not (fixnum? count)) (fx< count 0))
      (error "fiber-semaphore-acquire!: expected non-negative fixnum count" count))
  (let ((st (%fsem-try-acquire-status-c! sem count)))
    (cond
      ((fx= st 1) #t)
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
             (else (loop)))))))))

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
      (let ((perm (%fsem-permits sem))
            (lock (%fsem-lock sem))
            (woken '()))
        (%spin-lock! lock)
        (let ((stolen (%fsem-steal-to-waitbit! perm)))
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

(define (fiber-semaphore-release! sem #!optional (count 1))
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-release!: expected fiber-semaphore" sem))
  (if (or (not (fixnum? count)) (fx< count 0))
      (error "fiber-semaphore-release!: expected non-negative fixnum count" count))
  (if (fx> count 0)
      (if (not (%fsem-release-fast-c! sem count))
          ;; Contended or closed path: FIFO multi-permit grant from banked pool under sem.lock
          (let ((perm (%fsem-permits sem))
                (lock (%fsem-lock sem))
                (woken '()))
            (%spin-lock! lock)
            (let ((stolen (%fsem-steal-to-waitbit! perm)))
              (if (not (eq? stolen 'closed))
                  (let ((pool (fx+ (fx+ (%fsem-banked sem) stolen) count)))
                    (set! woken (%fsem-drain-locked! sem pool)))))
            (%spin-unlock! lock)
            (let wake ((ws woken))
              (if (pair? ws)
                  (let ((fk (car ws)))
                    (%fk-val-set! fk #t)
                    (%wake-fk! fk)
                    (wake (cdr ws))))))))
  #!void)

;; Tokio-parity alias for adding permits to an open semaphore (safe no-op if closed).
(define (fiber-semaphore-add-permits! sem count)
  (fiber-semaphore-release! sem count))

;; Gracefully closes `sem`: blocks all future acquisitions, clears permits, and
;; wakes every currently parked waiter immediately with %FSEM-CLOSED.
(define (fiber-semaphore-close! sem)
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-close!: expected fiber-semaphore" sem))
  (let ((perm (%fsem-permits sem))
        (lock (%fsem-lock sem))
        (woken '()))
    (%spin-lock! lock)
    (%fxatom-set-seq! perm 2)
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

;;;----------------------------------------------------------------------------
;;; Lazy Token-Bucket Rate Limiter (fiber-rate-limiter)
;;;
;;; Zero-background-fiber O(1) lazy monotonic token-bucket limiter pairing an
;;; unboxed 4-double `f64vector` `[rate, burst, tokens, last_mono]` with a
;;; `fiber-mutex` whose 128B-padded waiter-bit word enables a single-C-call
;;; zero-allocation fast path (`clock_gettime` outside the critical section,
;;; bounded try-lock with immediate bail when waiters are queued) and clean
;;; FIFO fiber parking under heavy SMP contention.

(define-type fiber-rate-limiter
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000018
  constructor: %make-fiber-rate-limiter
  predicate: fiber-rate-limiter?
  (mtx   %frl-mtx)    ;; fiber-mutex (128B-padded state + FIFO waiter queue)
  (state %frl-state)) ;; f64vector[4]: 0=rate, 1=burst, 2=tokens, 3=last_mono

(define (%frl-init-time-c! st)
  (macro-if-c-compiled
   (##c-code
    "double *___st = ___CAST(double*, ___BODY_AS(___ARG1, ___tF64VECTOR));
     ___st[3] = fiber_monotonic_secs();
     ___RESULT = ___VOID;"
    st)
   (##f64vector-set! st 3 (real-time))))

(define (make-fiber-rate-limiter rate-per-sec #!optional (burst 1))
  (if (or (not (real? rate-per-sec)) (<= rate-per-sec 0))
      (error "make-fiber-rate-limiter: expected positive real rate" rate-per-sec))
  (if (or (not (real? burst)) (<= burst 0))
      (error "make-fiber-rate-limiter: expected positive real burst" burst))
  (let* ((fl-rate (exact->inexact rate-per-sec))
         (fl-burst (exact->inexact burst))
         (st (##make-f64vector 4 0.0)))
    (##f64vector-set! st 0 fl-rate)
    (##f64vector-set! st 1 fl-burst)
    (##f64vector-set! st 2 fl-burst)
    (%frl-init-time-c! st)
    (%make-fiber-rate-limiter (make-fiber-mutex) st)))

;; Hybrid zero-allocation single-C-call unboxed token-bucket try-acquire:
;; reads monotonic clock OUTSIDE the lock, acquires `mtx.locked` via fast
;; bounded CAS(0 -> 1) (bailing immediately if waiters are queued, state==3),
;; performs unboxed refill + consume, and releases via CAS(1 -> 0).
;; Returns:
;;   1  = acquired cleanly (no waiters)
;;   0  = insufficient tokens (no waiters)
;;   2  = acquired, caller must call `(%fmtx-unlock-checked! mtx)`
;;   3  = insufficient, caller must call `(%fmtx-unlock-checked! mtx)`
;;  -1  = req > burst error
;;  -2  = contended; caller falls back to parking `(fiber-mutex-lock! mtx)`
(define (%frl-try-acquire-c! rl req)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     double *___st = ___CAST(double*, ___BODY_AS(___f[2], ___tF64VECTOR));
     double ___req = ___FIXNUMP(___ARG2) ? (double)___INT(___ARG2) : ___F64UNBOX(___ARG2);
     double ___burst = ___st[1];
     if (___req > ___burst) {
       ___RESULT = ___FIX(-1);
     } else {
       double ___now = fiber_monotonic_secs();
       ___WORD *___mf = ___BODY_AS(___f[1], ___tSTRUCTURE);
       ___VOLATILE ___WORD *___lp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___mf[1], ___tVECTOR));
       int ___got = 0;
       if (___atomic_word_cas(___lp, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
         ___got = 1;
       } else {
         int ___sp;
         for (___sp = 0; ___sp < 8; ___sp++) {
           ___WORD ___cur = ___atomic_word_load(___lp, 0);
           if (___cur == ___FIX(3)) break;
           if (___cur == ___FIX(0)) {
             if (___atomic_word_cas(___lp, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
               ___got = 1;
               break;
             }
           }
           int ___pmax = 1 << (___sp < 3 ? ___sp : 3);
           int ___p;
           for (___p = 0; ___p < ___pmax; ___p++) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
           }
         }
       }
       if (!___got) {
         ___RESULT = ___FIX(-2);
       } else {
         double ___elapsed = ___now - ___st[3];
         double ___avail = ___st[2];
         if (___elapsed > 0.0) {
           ___avail += ___elapsed * ___st[0];
           if (___avail > ___burst) ___avail = ___burst;
           ___st[3] = ___now;
         }
         ___WORD ___ok = 0;
         if (___avail >= ___req) {
           ___st[2] = ___avail - ___req;
           ___ok = 1;
         } else {
           ___st[2] = ___avail;
         }
         if (___atomic_word_cas(___lp, ___FIX(1), ___FIX(0), 2) == ___FIX(1)) {
           ___RESULT = ___FIX(___ok);
         } else {
           ___RESULT = ___FIX(___ok ? 2 : 3);
         }
       }
     }"
    rl req)
   (let* ((st (%frl-state rl))
          (burst (##f64vector-ref st 1))
          (r (exact->inexact req)))
     (if (> r burst) -1 -2))))

;; Unboxed refill+consume helper; caller MUST hold `(%frl-mtx rl)`.
(define (%frl-try-acquire-locked-c! rl req)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     double *___st = ___CAST(double*, ___BODY_AS(___f[2], ___tF64VECTOR));
     double ___req = ___FIXNUMP(___ARG2) ? (double)___INT(___ARG2) : ___F64UNBOX(___ARG2);
     double ___burst = ___st[1];
     double ___now = fiber_monotonic_secs();
     double ___elapsed = ___now - ___st[3];
     double ___avail = ___st[2];
     if (___elapsed > 0.0) {
       ___avail += ___elapsed * ___st[0];
       if (___avail > ___burst) ___avail = ___burst;
       ___st[3] = ___now;
     }
     if (___avail >= ___req) {
       ___st[2] = ___avail - ___req;
       ___RESULT = ___TRU;
     } else {
       ___st[2] = ___avail;
       ___RESULT = ___FAL;
     }"
    rl req)
   (let* ((st (%frl-state rl))
          (burst (##f64vector-ref st 1))
          (r (exact->inexact req))
          (now (real-time))
          (elapsed (- now (##f64vector-ref st 3)))
          (avail (if (> elapsed 0.0)
                     (let ((a (+ (##f64vector-ref st 2) (* elapsed (##f64vector-ref st 0)))))
                       (##f64vector-set! st 3 now)
                       (if (> a burst) burst a))
                     (##f64vector-ref st 2))))
     (if (>= avail r)
         (begin (##f64vector-set! st 2 (- avail r)) #t)
         (begin (##f64vector-set! st 2 avail) #f)))))

;; Refills and either consumes `req` (returning #t) or writes needed wait seconds
;; into `out-f64[0]` and returns #f. Caller MUST hold `(%frl-mtx rl)`.
(define (%frl-refill-need-locked-c! rl req out-f64)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     double *___st = ___CAST(double*, ___BODY_AS(___f[2], ___tF64VECTOR));
     double ___req = ___FIXNUMP(___ARG2) ? (double)___INT(___ARG2) : ___F64UNBOX(___ARG2);
     double *___out = ___CAST(double*, ___BODY_AS(___ARG3, ___tF64VECTOR));
     double ___burst = ___st[1];
     double ___now = fiber_monotonic_secs();
     double ___elapsed = ___now - ___st[3];
     double ___avail = ___st[2];
     if (___elapsed > 0.0) {
       ___avail += ___elapsed * ___st[0];
       if (___avail > ___burst) ___avail = ___burst;
       ___st[3] = ___now;
     }
     if (___avail >= ___req) {
       ___st[2] = ___avail - ___req;
       ___RESULT = ___TRU;
     } else {
       ___st[2] = ___avail;
       ___out[0] = (___req - ___avail) / ___st[0];
       ___RESULT = ___FAL;
     }"
    rl req out-f64)
   (let* ((st (%frl-state rl))
          (burst (##f64vector-ref st 1))
          (rate (##f64vector-ref st 0))
          (r (exact->inexact req))
          (now (real-time))
          (elapsed (- now (##f64vector-ref st 3)))
          (avail (if (> elapsed 0.0)
                     (let ((a (+ (##f64vector-ref st 2) (* elapsed rate))))
                       (##f64vector-set! st 3 now)
                       (if (> a burst) burst a))
                     (##f64vector-ref st 2))))
     (if (>= avail r)
         (begin (##f64vector-set! st 2 (- avail r)) #t)
         (begin (##f64vector-set! st 2 avail)
                (##f64vector-set! out-f64 0 (/ (- r avail) rate))
                #f)))))

;; Refills and writes current available tokens into `out-f64[0]`.
;; Caller MUST hold `(%frl-mtx rl)`.
(define (%frl-available-locked-c! rl out-f64)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     double *___st = ___CAST(double*, ___BODY_AS(___f[2], ___tF64VECTOR));
     double *___out = ___CAST(double*, ___BODY_AS(___ARG2, ___tF64VECTOR));
     double ___burst = ___st[1];
     double ___now = fiber_monotonic_secs();
     double ___elapsed = ___now - ___st[3];
     double ___avail = ___st[2];
     if (___elapsed > 0.0) {
       ___avail += ___elapsed * ___st[0];
       if (___avail > ___burst) ___avail = ___burst;
       ___st[2] = ___avail;
       ___st[3] = ___now;
     }
     ___out[0] = ___avail;
     ___RESULT = ___VOID;"
    rl out-f64)
   (let* ((st (%frl-state rl))
          (burst (##f64vector-ref st 1))
          (rate (##f64vector-ref st 0))
          (now (real-time))
          (elapsed (- now (##f64vector-ref st 3)))
          (avail (if (> elapsed 0.0)
                     (let ((a (+ (##f64vector-ref st 2) (* elapsed rate))))
                       (##f64vector-set! st 3 now)
                       (if (> a burst) burst a))
                     (##f64vector-ref st 2))))
     (##f64vector-set! st 2 avail)
     (##f64vector-set! out-f64 0 avail))))

(define (fiber-rate-limiter-available-tokens rl)
  (if (not (fiber-rate-limiter? rl))
      (error "fiber-rate-limiter-available-tokens: expected fiber-rate-limiter" rl))
  (let ((out (##make-f64vector 1 0.0))
        (mtx (%frl-mtx rl)))
    (fiber-mutex-lock! mtx)
    (%frl-available-locked-c! rl out)
    (%fmtx-unlock-checked! mtx)
    (##f64vector-ref out 0)))

(define (fiber-rate-limiter-try-acquire! rl #!optional (tokens 1))
  (if (not (fiber-rate-limiter? rl))
      (error "fiber-rate-limiter-try-acquire!: expected fiber-rate-limiter" rl))
  (if (or (not (real? tokens)) (<= tokens 0))
      (error "fiber-rate-limiter-try-acquire!: expected positive real tokens" tokens))
  (let* ((req (if (or (fixnum? tokens) (flonum? tokens)) tokens (exact->inexact tokens)))
         (rc (%frl-try-acquire-c! rl req)))
    (cond
      ((fx= rc 1) #t)
      ((fx= rc 0) #f)
      ((fx= rc 2) (%fmtx-unlock-checked! (%frl-mtx rl)) #t)
      ((fx= rc 3) (%fmtx-unlock-checked! (%frl-mtx rl)) #f)
      ((fx= rc -2)
       (let ((mtx (%frl-mtx rl)))
         (fiber-mutex-lock! mtx)
         (let ((ok? (%frl-try-acquire-locked-c! rl req)))
           (%fmtx-unlock-checked! mtx)
           ok?)))
      (else
       (error "fiber-rate-limiter-try-acquire!: requested tokens exceed burst" tokens)))))

(define (fiber-rate-limiter-acquire! rl #!optional (tokens 1) (timeout-secs #f))
  (if (not (fiber-rate-limiter? rl))
      (error "fiber-rate-limiter-acquire!: expected fiber-rate-limiter" rl))
  (if (or (not (real? tokens)) (<= tokens 0))
      (error "fiber-rate-limiter-acquire!: expected positive real tokens" tokens))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-rate-limiter-acquire!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((req (if (or (fixnum? tokens) (flonum? tokens)) tokens (exact->inexact tokens)))
         (rc (%frl-try-acquire-c! rl req)))
    (cond
      ((fx= rc 1) #t)
      ((fx= rc 2) (%fmtx-unlock-checked! (%frl-mtx rl)) #t)
      ((fx= rc -1)
       (error "fiber-rate-limiter-acquire!: requested tokens exceed burst" tokens))
      (else
       (if (fx= rc 3) (%fmtx-unlock-checked! (%frl-mtx rl)))
       (if (and (fx= rc -2)
                (let ((mtx (%frl-mtx rl)))
                  (fiber-mutex-lock! mtx)
                  (let ((ok? (%frl-try-acquire-locked-c! rl req)))
                    (%fmtx-unlock-checked! mtx)
                    ok?)))
           #t
           (if (and timeout-secs (= timeout-secs 0))
               #f
               (let ((out (##make-f64vector 1 0.0))
                     (mtx (%frl-mtx rl))
                     (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
                 (let loop ()
                   (fiber-mutex-lock! mtx)
                   (let ((ok? (%frl-refill-need-locked-c! rl req out)))
                     (%fmtx-unlock-checked! mtx)
                     (if ok?
                         #t
                         (let ((need (##f64vector-ref out 0)))
                           (if deadline
                               (let ((rem (- deadline (real-time))))
                                 (if (<= rem 0.0)
                                     #f
                                     (begin
                                       (fiber-sleep! (if (< need rem) need rem))
                                       (loop))))
                               (begin
                                 (fiber-sleep! need)
                                 (loop))))))))))))))

(define (with-fiber-rate-limit rl thunk)
  (if (not (fiber-rate-limiter? rl))
      (error "with-fiber-rate-limit: expected fiber-rate-limiter" rl))
  (if (not (procedure? thunk))
      (error "with-fiber-rate-limit: expected procedure" thunk))
  (fiber-rate-limiter-acquire! rl 1)
  (thunk))

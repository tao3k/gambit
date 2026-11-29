;;;============================================================================

;;; File: "locks.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fiber Synchronization Locks, Barriers, Condition Variables, Once & Latch:
;;;   - Lock-Free Counting Semaphore (fiber-semaphore)
;;;   - Lock-Free Binary Mutual Exclusion Lock (fiber-mutex)
;;;   - Writer-Fair Lock-Free Read-Write Lock (fiber-rwlock)
;;;   - Reusable Multi-Generation Barrier (fiber-barrier)
;;;   - Condition Variable with Optional Timeout (fiber-condvar)
;;;   - Poison-Free Single-Init Cell (fiber-once)
;;;   - Lock-Free Countdown Latch (fiber-latch)

;;;----------------------------------------------------------------------------
;;; Lock-Free Counting Fiber Semaphore (Zero-Lock Fast Path + Dekker Parking)

(define-type fiber-semaphore
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000009
  constructor: %make-fiber-semaphore
  predicate: fiber-semaphore?
  (permits     %fsem-permits)      ;; 128B-padded fxatom >= 0
  (waiters-cnt %fsem-waiters-cnt)  ;; 128B-padded fxatom >= 0
  (lock        %fsem-lock)         ;; fxatom spinlock for wait-q
  (wait-q      %fsem-wait-q))      ;; intrusive %wait-q of parked %fiber-k

(define (make-fiber-semaphore initial-permits)
  (if (or (not (fixnum? initial-permits)) (fx< initial-permits 0))
      (error "make-fiber-semaphore: expected non-negative fixnum" initial-permits))
  (%make-fiber-semaphore
   (%make-padded-fxatom initial-permits)
   (%make-padded-fxatom 0)
   (%make-fxatom 0)
   (%make-wait-q #f #f)))

(define (fiber-semaphore-try-acquire! sem)
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-try-acquire!: expected fiber-semaphore" sem))
  (let ((perm (%fsem-permits sem)))
    (let loop ()
      (let ((p (%fxatom-load-acq perm)))
        (if (fx<= p 0)
            #f
            (if (fx= (%fxatom-cas-seq! perm p (fx- p 1)) p)
                #t
                (loop)))))))

(define (%sem-park-cont! raw-k sem)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%fsem-lock sem))
         (wc (%fsem-waiters-cnt sem))
         (wq (%fsem-wait-q sem)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (%fxatom-set-seq! wc (fx+ (##vector-ref wc 0) 1))
    (%seq-cst-fence!)
    (if (fiber-semaphore-try-acquire! sem)
        (begin
          (%fxatom-set-seq! wc (fx- (##vector-ref wc 0) 1))
          (%spin-unlock! lock)
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (##continuation-return raw-k #t))
        (begin
          (%wq-push! wq fk)
          (%spin-unlock! lock)
          (%sched-switch-next! ctx)))))

(define (fiber-semaphore-acquire! sem)
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-acquire!: expected fiber-semaphore" sem))
  (if (fiber-semaphore-try-acquire! sem)
      #t
      (if (%worker-ctx? (%carrier-wctx))
          (begin
            (##continuation-capture %sem-park-cont! sem)
            #t)
          (let loop ()
            (thread-yield!)
            (if (fiber-semaphore-try-acquire! sem)
                #t
                (loop))))))

(define (fiber-semaphore-release! sem #!optional (count 1))
  (if (not (fiber-semaphore? sem))
      (error "fiber-semaphore-release!: expected fiber-semaphore" sem))
  (if (or (not (fixnum? count)) (fx< count 0))
      (error "fiber-semaphore-release!: expected non-negative fixnum count" count))
  (if (fx> count 0)
      (let ((perm (%fsem-permits sem))
            (wc (%fsem-waiters-cnt sem))
            (lock (%fsem-lock sem))
            (wq (%fsem-wait-q sem)))
        (if (fx= (%fxatom-load-seq wc) 0)
            ;; Uncontended lock-free fast path + Dekker post-add waiter check
            (begin
              (%fxatom-add-acqrel! perm count)
              (%seq-cst-fence!)
              (if (fx> (%fxatom-load-seq wc) 0)
                  (let ((woken '()))
                    (%spin-lock! lock)
                    (let drain ()
                      (if (and (not (%wq-empty? wq))
                               (fiber-semaphore-try-acquire! sem))
                          (begin
                            (set! woken (cons (%wq-pop! wq) woken))
                            (%fxatom-set-seq! wc (fx- (##vector-ref wc 0) 1))
                            (drain))))
                    (%spin-unlock! lock)
                    (let wake ((ws woken))
                      (if (pair? ws)
                          (let ((fk (car ws)))
                            (%fk-val-set! fk #t)
                            (%wake-fk! fk)
                            (wake (cdr ws))))))))
            ;; Contended path: direct permit handoff to parked waiters under lock
            (let ((woken '())
                  (rem count))
              (%spin-lock! lock)
              (let pop ((r count))
                (if (and (fx> r 0) (not (%wq-empty? wq)))
                    (begin
                      (set! woken (cons (%wq-pop! wq) woken))
                      (%fxatom-set-seq! wc (fx- (##vector-ref wc 0) 1))
                      (pop (fx- r 1)))
                    (set! rem r)))
              (if (fx> rem 0)
                  (%fxatom-add-acqrel! perm rem))
              (%spin-unlock! lock)
              (let wake ((ws woken))
                (if (pair? ws)
                    (let ((fk (car ws)))
                      (%fk-val-set! fk #t)
                      (%wake-fk! fk)
                      (wake (cdr ws)))))))))
  #!void)

(define (with-fiber-semaphore sem thunk)
  (if (not (fiber-semaphore? sem))
      (error "with-fiber-semaphore: expected fiber-semaphore" sem))
  (if (not (procedure? thunk))
      (error "with-fiber-semaphore: expected procedure" thunk))
  (fiber-semaphore-acquire! sem)
  (with-finally thunk (lambda () (fiber-semaphore-release! sem 1))))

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
  (locked %fmtx-locked)            ;; 128B-padded fxatom: 0=FREE, 1=LOCKED, 3=LOCKED|WAITERS
  (lock   %fmtx-lock)              ;; fxatom spinlock for wait-q
  (wait-q %fmtx-wait-q))           ;; intrusive %wait-q of parked %fiber-k

(define (make-fiber-mutex)
  (%make-fiber-mutex
   (%make-padded-fxatom 0)
   (%make-fxatom 0)
   (%make-wait-q #f #f)))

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

(define (%mtx-park-cont! raw-k mtx)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (locked (%fmtx-locked mtx))
         (lock (%fmtx-lock mtx))
         (wq (%fmtx-wait-q mtx))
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
        (begin
          (%wq-push! wq fk)
          (%spin-unlock! lock)
          (%sched-switch-next! ctx)))))

(define (fiber-mutex-lock! mtx)
  (if (not (fiber-mutex? mtx))
      (error "fiber-mutex-lock!: expected fiber-mutex" mtx))
  (if (%fmtx-try-lock-c! mtx)
      #t
      (if (%worker-ctx? (%carrier-wctx))
          (begin
            (##continuation-capture %mtx-park-cont! mtx)
            #t)
          (let loop ()
            (thread-yield!)
            (if (%fmtx-try-lock-c! mtx)
                #t
                (loop))))))

(define (fiber-mutex-unlock! mtx)
  (if (not (fiber-mutex? mtx))
      (error "fiber-mutex-unlock!: expected fiber-mutex" mtx))
  (let ((st (%fmtx-unlock-fast-c! mtx)))
    (cond
      ((fx= st 0) #!void)
      ((fx= st 1) (error "fiber-mutex-unlock!: mutex not locked" mtx))
      (else
       ;; Contended path (state == 3): direct ownership handoff under mtx.lock
       (let ((locked (%fmtx-locked mtx))
             (lock (%fmtx-lock mtx))
             (wq (%fmtx-wait-q mtx))
             (wfk #f)
             (not-locked? #f))
         (%spin-lock! lock)
         (cond
           ((fx= (%fxatom-load-acq locked) 0)
            (set! not-locked? #t))
           ((not (%wq-empty? wq))
            (set! wfk (%wq-pop! wq))
            (%fxatom-set-seq! locked (if (%wq-empty? wq) 1 3)))
           (else
            (let ((cur (%fxatom-load-acq locked)))
              (if (fx= cur 0)
                  (set! not-locked? #t)
                  (if (not (fx= (%fxatom-cas-seq! locked cur 0) cur))
                      (set! not-locked? #t))))))
         (%spin-unlock! lock)
         (if not-locked?
             (error "fiber-mutex-unlock!: mutex not locked" mtx))
         (if wfk
             (begin
               (%fk-val-set! wfk #t)
               (%wake-fk! wfk)))
         #!void)))))

(define (with-fiber-mutex mtx thunk)
  (if (not (fiber-mutex? mtx))
      (error "with-fiber-mutex: expected fiber-mutex" mtx))
  (if (not (procedure? thunk))
      (error "with-fiber-mutex: expected procedure" thunk))
  (fiber-mutex-lock! mtx)
  (with-finally thunk (lambda () (fiber-mutex-unlock! mtx))))

;;;----------------------------------------------------------------------------
;;; Writer-Fair Lock-Free Fiber Read-Write Lock (fiber-rwlock)
;;;
;;; State encoding (128B-padded atomic fixnum):
;;;   0  : unlocked
;;;   >0 : number of active concurrent readers
;;;   -1 : exclusive writer holds lock
;;; Writer-fairness: once waiting-writers > 0, newly arriving fast-path readers
;;; park in read-q so writers never starve under continuous read traffic.

(define-type fiber-rwlock
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000C
  constructor: %make-fiber-rwlock
  predicate: fiber-rwlock?
  (state           %frw-state)           ;; 128B-padded fxatom: 0=FREE, >0=readers, -1=writer
  (waiters-cnt     %frw-waiters-cnt)     ;; 128B-padded fxatom: |read-q| + |write-q|
  (waiting-writers %frw-waiting-writers) ;; 128B-padded fxatom: queued writers
  (lock            %frw-lock)            ;; fxatom spinlock for wait queues
  (read-q          %frw-read-q)          ;; intrusive %wait-q of parked readers
  (write-q         %frw-write-q))        ;; intrusive %wait-q of parked writers

(define (make-fiber-rwlock)
  (%make-fiber-rwlock
   (%make-padded-fxatom 0)
   (%make-padded-fxatom 0)
   (%make-padded-fxatom 0)
   (%make-fxatom 0)
   (%make-wait-q #f #f)
   (%make-wait-q #f #f)))

(define (%rw-try-read-raw! rw)
  (let ((state (%frw-state rw))
        (ww (%frw-waiting-writers rw)))
    (let loop ()
      (if (not (fx= (%fxatom-load-acq ww) 0))
          #f
          (let ((s (%fxatom-load-acq state)))
            (if (fx< s 0)
                #f
                (if (fx= (%fxatom-cas-seq! state s (fx+ s 1)) s)
                    #t
                    (loop))))))))

(define (fiber-rwlock-try-read-lock! rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-try-read-lock!: expected fiber-rwlock" rw))
  (%rw-try-read-raw! rw))

(define (fiber-rwlock-try-write-lock! rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-try-write-lock!: expected fiber-rwlock" rw))
  (fx= (%fxatom-cas-seq! (%frw-state rw) 0 -1) 0))

(define (%rw-dispatch-waiters! rw)
  (let ((state (%frw-state rw))
        (wc (%frw-waiters-cnt rw))
        (ww (%frw-waiting-writers rw))
        (lock (%frw-lock rw))
        (rq (%frw-read-q rw))
        (wq (%frw-write-q rw))
        (wake-writer #f)
        (wake-readers '()))
    (%spin-lock! lock)
    (cond
      ((not (%wq-empty? wq))
       (if (fx= (%fxatom-cas-seq! state 0 -1) 0)
           (begin
             (set! wake-writer (%wq-pop! wq))
             (%fxatom-set-seq! ww (fx- (##vector-ref ww 0) 1))
             (%fxatom-set-seq! wc (fx- (##vector-ref wc 0) 1)))))
      ((not (%wq-empty? rq))
       (let ((popped '())
             (cnt 0))
         (let drain ()
           (if (not (%wq-empty? rq))
               (begin
                 (set! popped (cons (%wq-pop! rq) popped))
                 (set! cnt (fx+ cnt 1))
                 (drain))))
         (let try-grant ()
           (let ((s (%fxatom-load-acq state)))
             (cond
               ((fx< s 0)
                (let restore ((xs (reverse popped)))
                  (if (pair? xs)
                      (begin
                        (%wq-push! rq (car xs))
                        (restore (cdr xs))))))
               ((fx= (%fxatom-cas-seq! state s (fx+ s cnt)) s)
                (%fxatom-set-seq! wc (fx- (##vector-ref wc 0) cnt))
                (set! wake-readers popped))
               (else
                (try-grant))))))))
    (%spin-unlock! lock)
    (if wake-writer
        (begin
          (%fk-val-set! wake-writer #t)
          (%wake-fk! wake-writer)))
    (let wake ((rs wake-readers))
      (if (pair? rs)
          (let ((rfk (car rs)))
            (%fk-val-set! rfk #t)
            (%wake-fk! rfk)
            (wake (cdr rs)))))))

(define (%rw-read-park-cont! raw-k rw)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%frw-lock rw))
         (wc (%frw-waiters-cnt rw))
         (rq (%frw-read-q rw)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (%fxatom-set-seq! wc (fx+ (##vector-ref wc 0) 1))
    (%seq-cst-fence!)
    (if (%rw-try-read-raw! rw)
        (begin
          (%fxatom-set-seq! wc (fx- (##vector-ref wc 0) 1))
          (%spin-unlock! lock)
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (##continuation-return raw-k #t))
        (begin
          (%wq-push! rq fk)
          (%spin-unlock! lock)
          (%sched-switch-next! ctx)))))

(define (%rw-write-park-cont! raw-k rw)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (%frw-state rw))
         (lock (%frw-lock rw))
         (wc (%frw-waiters-cnt rw))
         (ww (%frw-waiting-writers rw))
         (wq (%frw-write-q rw)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (%fxatom-set-seq! ww (fx+ (##vector-ref ww 0) 1))
    (%fxatom-set-seq! wc (fx+ (##vector-ref wc 0) 1))
    (%seq-cst-fence!)
    (if (fx= (%fxatom-cas-seq! state 0 -1) 0)
        (begin
          (%fxatom-set-seq! ww (fx- (##vector-ref ww 0) 1))
          (%fxatom-set-seq! wc (fx- (##vector-ref wc 0) 1))
          (%spin-unlock! lock)
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (##continuation-return raw-k #t))
        (begin
          (%wq-push! wq fk)
          (%spin-unlock! lock)
          (%sched-switch-next! ctx)))))

(define (fiber-rwlock-read-lock! rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-read-lock!: expected fiber-rwlock" rw))
  (if (%rw-try-read-raw! rw)
      #t
      (if (%worker-ctx? (%carrier-wctx))
          (begin
            (##continuation-capture %rw-read-park-cont! rw)
            #t)
          (let loop ()
            (thread-yield!)
            (if (%rw-try-read-raw! rw)
                #t
                (loop))))))

(define (fiber-rwlock-write-lock! rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-write-lock!: expected fiber-rwlock" rw))
  (if (fx= (%fxatom-cas-seq! (%frw-state rw) 0 -1) 0)
      #t
      (if (%worker-ctx? (%carrier-wctx))
          (begin
            (##continuation-capture %rw-write-park-cont! rw)
            #t)
          (let ((state (%frw-state rw)))
            (let loop ()
              (thread-yield!)
              (if (fx= (%fxatom-cas-seq! state 0 -1) 0)
                  #t
                  (loop)))))))

(define (fiber-rwlock-read-unlock! rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-read-unlock!: expected fiber-rwlock" rw))
  (let ((state (%frw-state rw))
        (wc (%frw-waiters-cnt rw)))
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (if (fx<= s 0)
            (error "fiber-rwlock-read-unlock!: rwlock not read-locked" rw)
            (if (fx= (%fxatom-cas-seq! state s (fx- s 1)) s)
                (if (fx= s 1)
                    (begin
                      (%seq-cst-fence!)
                      (if (fx> (%fxatom-load-seq wc) 0)
                          (%rw-dispatch-waiters! rw))))
                (loop))))))
  #!void)

(define (fiber-rwlock-write-unlock! rw)
  (if (not (fiber-rwlock? rw))
      (error "fiber-rwlock-write-unlock!: expected fiber-rwlock" rw))
  (if (not (fx= (%fxatom-cas-seq! (%frw-state rw) -1 0) -1))
      (error "fiber-rwlock-write-unlock!: rwlock not write-locked" rw))
  (%seq-cst-fence!)
  (if (fx> (%fxatom-load-seq (%frw-waiters-cnt rw)) 0)
      (%rw-dispatch-waiters! rw))
  #!void)

(define (with-fiber-read-lock rw thunk)
  (if (not (fiber-rwlock? rw))
      (error "with-fiber-read-lock: expected fiber-rwlock" rw))
  (if (not (procedure? thunk))
      (error "with-fiber-read-lock: expected procedure" thunk))
  (fiber-rwlock-read-lock! rw)
  (with-finally thunk (lambda () (fiber-rwlock-read-unlock! rw))))

(define (with-fiber-write-lock rw thunk)
  (if (not (fiber-rwlock? rw))
      (error "with-fiber-write-lock: expected fiber-rwlock" rw))
  (if (not (procedure? thunk))
      (error "with-fiber-write-lock: expected procedure" thunk))
  (fiber-rwlock-write-lock! rw)
  (with-finally thunk (lambda () (fiber-rwlock-write-unlock! rw))))

;;;----------------------------------------------------------------------------
;;; Lazy Token-Bucket Rate Limiter (fiber-rate-limiter)
;;;
;;; Zero-background-fiber O(1) lazy timestamp token-bucket limiter protected by
;;; a fiber-mutex. Supports non-blocking `fiber-rate-limiter-try-acquire!`,
;;; blocking/timeout `fiber-rate-limiter-acquire!`, and `with-fiber-rate-limit`.

(define-type fiber-rate-limiter
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000018
  constructor: %make-fiber-rate-limiter
  predicate: fiber-rate-limiter?
  (mtx       %frl-mtx)
  (rate      %frl-rate)                          ;; flonum > 0.0 (tokens / sec)
  (burst     %frl-burst)                         ;; flonum > 0.0 (max tokens)
  (tokens    %frl-tokens    %frl-tokens-set!)    ;; flonum in [0.0, burst]
  (last-time %frl-last-time %frl-last-time-set!));; flonum seconds (real-time)

(define (make-fiber-rate-limiter rate-per-sec #!optional (burst 1))
  (if (or (not (real? rate-per-sec)) (<= rate-per-sec 0))
      (error "make-fiber-rate-limiter: expected positive real rate" rate-per-sec))
  (if (or (not (real? burst)) (<= burst 0))
      (error "make-fiber-rate-limiter: expected positive real burst" burst))
  (let ((fl-rate (exact->inexact rate-per-sec))
        (fl-burst (exact->inexact burst))
        (now (real-time)))
    (%make-fiber-rate-limiter (make-fiber-mutex) fl-rate fl-burst fl-burst now)))

(define (%frl-refill-locked! rl now)
  (let* ((last (%frl-last-time rl))
         (elapsed (- now last)))
    (if (> elapsed 0.0)
        (let* ((burst (%frl-burst rl))
               (avail (+ (%frl-tokens rl) (* elapsed (%frl-rate rl))))
               (clamped (if (> avail burst) burst avail)))
          (%frl-tokens-set! rl clamped)
          (%frl-last-time-set! rl now)
          clamped)
        (%frl-tokens rl))))

(define (fiber-rate-limiter-try-acquire! rl #!optional (tokens 1))
  (if (not (fiber-rate-limiter? rl))
      (error "fiber-rate-limiter-try-acquire!: expected fiber-rate-limiter" rl))
  (if (or (not (real? tokens)) (<= tokens 0))
      (error "fiber-rate-limiter-try-acquire!: expected positive real tokens" tokens))
  (let ((req (exact->inexact tokens)))
    (if (> req (%frl-burst rl))
        (error "fiber-rate-limiter-try-acquire!: requested tokens exceed burst" tokens))
    (with-fiber-mutex
     (%frl-mtx rl)
     (lambda ()
       (let ((avail (%frl-refill-locked! rl (real-time))))
         (if (>= avail req)
             (begin
               (%frl-tokens-set! rl (- avail req))
               #t)
             #f))))))

(define (fiber-rate-limiter-acquire! rl #!optional (tokens 1) (timeout-secs #f))
  (if (not (fiber-rate-limiter? rl))
      (error "fiber-rate-limiter-acquire!: expected fiber-rate-limiter" rl))
  (if (or (not (real? tokens)) (<= tokens 0))
      (error "fiber-rate-limiter-acquire!: expected positive real tokens" tokens))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-rate-limiter-acquire!: expected non-negative real timeout or #f" timeout-secs))
  (let ((req (exact->inexact tokens)))
    (if (> req (%frl-burst rl))
        (error "fiber-rate-limiter-acquire!: requested tokens exceed burst" tokens))
    (let ((mtx (%frl-mtx rl))
          (rate (%frl-rate rl))
          (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
      (let loop ()
        (let ((wait-secs
               (with-fiber-mutex
                mtx
                (lambda ()
                  (let* ((now (real-time))
                         (avail (%frl-refill-locked! rl now)))
                    (if (>= avail req)
                        (begin
                          (%frl-tokens-set! rl (- avail req))
                          #f)
                        (let ((need (/ (- req avail) rate)))
                          (if deadline
                              (let ((rem (- deadline now)))
                                (if (<= rem 0.0)
                                    'timeout
                                    (if (< need rem) need rem)))
                              need))))))))
          (cond
            ((not wait-secs) #t)
            ((eq? wait-secs 'timeout) #f)
            (else
             (fiber-sleep! wait-secs)
             (loop))))))))

(define (with-fiber-rate-limit rl thunk)
  (if (not (fiber-rate-limiter? rl))
      (error "with-fiber-rate-limit: expected fiber-rate-limiter" rl))
  (if (not (procedure? thunk))
      (error "with-fiber-rate-limit: expected procedure" thunk))
  (fiber-rate-limiter-acquire! rl 1)
  (thunk))

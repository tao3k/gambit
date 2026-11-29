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
;;; Lock-Free Fiber Mutex (Strict Binary Mutual Exclusion + Direct Handoff)

(define-type fiber-mutex
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000A
  constructor: %make-fiber-mutex
  predicate: fiber-mutex?
  (locked      %fmtx-locked)       ;; 128B-padded fxatom: 0=FREE, 1=LOCKED
  (waiters-cnt %fmtx-waiters-cnt)  ;; 128B-padded fxatom >= 0
  (lock        %fmtx-lock)         ;; fxatom spinlock for wait-q
  (wait-q      %fmtx-wait-q))      ;; intrusive %wait-q of parked %fiber-k

(define (make-fiber-mutex)
  (%make-fiber-mutex
   (%make-padded-fxatom 0)
   (%make-padded-fxatom 0)
   (%make-fxatom 0)
   (%make-wait-q #f #f)))

(define (fiber-mutex-try-lock! mtx)
  (if (not (fiber-mutex? mtx))
      (error "fiber-mutex-try-lock!: expected fiber-mutex" mtx))
  (fx= (%fxatom-cas-seq! (%fmtx-locked mtx) 0 1) 0))

(define (%mtx-park-cont! raw-k mtx)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (locked (%fmtx-locked mtx))
         (lock (%fmtx-lock mtx))
         (wc (%fmtx-waiters-cnt mtx))
         (wq (%fmtx-wait-q mtx)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (%fxatom-set-seq! wc (fx+ (##vector-ref wc 0) 1))
    (%seq-cst-fence!)
    (if (fx= (%fxatom-cas-seq! locked 0 1) 0)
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

(define (fiber-mutex-lock! mtx)
  (if (not (fiber-mutex? mtx))
      (error "fiber-mutex-lock!: expected fiber-mutex" mtx))
  (if (fx= (%fxatom-cas-seq! (%fmtx-locked mtx) 0 1) 0)
      #t
      (if (%worker-ctx? (%carrier-wctx))
          (begin
            (##continuation-capture %mtx-park-cont! mtx)
            #t)
          (let ((locked (%fmtx-locked mtx)))
            (let loop ()
              (thread-yield!)
              (if (fx= (%fxatom-cas-seq! locked 0 1) 0)
                  #t
                  (loop)))))))

(define (fiber-mutex-unlock! mtx)
  (if (not (fiber-mutex? mtx))
      (error "fiber-mutex-unlock!: expected fiber-mutex" mtx))
  (let ((locked (%fmtx-locked mtx))
        (wc (%fmtx-waiters-cnt mtx))
        (lock (%fmtx-lock mtx))
        (wq (%fmtx-wait-q mtx)))
    (if (fx= (%fxatom-load-acq locked) 0)
        (error "fiber-mutex-unlock!: mutex not locked" mtx))
    (if (fx= (%fxatom-load-seq wc) 0)
        ;; Uncontended lock-free fast path + Dekker post-release waiter check
        (begin
          (if (not (fx= (%fxatom-cas-seq! locked 1 0) 1))
              (error "fiber-mutex-unlock!: mutex not locked" mtx))
          (%seq-cst-fence!)
          (if (fx> (%fxatom-load-seq wc) 0)
              (let ((wfk #f))
                (%spin-lock! lock)
                (if (and (not (%wq-empty? wq))
                         (fx= (%fxatom-cas-seq! locked 0 1) 0))
                    (begin
                      (set! wfk (%wq-pop! wq))
                      (%fxatom-set-seq! wc (fx- (##vector-ref wc 0) 1))))
                (%spin-unlock! lock)
                (if wfk
                    (begin
                      (%fk-val-set! wfk #t)
                      (%wake-fk! wfk))))))
        ;; Contended path: direct ownership handoff to next parked waiter under lock
        (let ((wfk #f)
              (not-locked? #f))
          (%spin-lock! lock)
          (cond
            ((fx= (%fxatom-load-acq locked) 0)
             (set! not-locked? #t))
            ((not (%wq-empty? wq))
             (set! wfk (%wq-pop! wq))
             (%fxatom-set-seq! wc (fx- (##vector-ref wc 0) 1)))
            (else
             (if (not (fx= (%fxatom-cas-seq! locked 1 0) 1))
                 (set! not-locked? #t))))
          (%spin-unlock! lock)
          (if not-locked?
              (error "fiber-mutex-unlock!: mutex not locked" mtx))
          (if wfk
              (begin
                (%fk-val-set! wfk #t)
                (%wake-fk! wfk))))))
  #!void)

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
;;; Reusable Multi-Generation Fiber Barrier (Exact Single-Leader Election)

(define-type fiber-barrier
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000B
  constructor: %make-fiber-barrier
  predicate: fiber-barrier?
  (parties   %fbar-parties)                      ;; fixnum >= 1
  (remaining %fbar-remaining %fbar-remaining-set!) ;; fixnum 1..parties
  (gen       %fbar-gen)                          ;; 128B-padded fxatom generation
  (lock      %fbar-lock)                         ;; fxatom spinlock
  (wait-q    %fbar-wait-q))                      ;; intrusive %wait-q

(define (make-fiber-barrier parties)
  (if (or (not (fixnum? parties)) (fx< parties 1))
      (error "make-fiber-barrier: expected positive fixnum parties" parties))
  (%make-fiber-barrier
   parties
   parties
   (%make-padded-fxatom 0)
   (%make-fxatom 0)
   (%make-wait-q #f #f)))

(define (%bar-park-cont! raw-k bar)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%fbar-lock bar))
         (wq (%fbar-wait-q bar)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (let ((rem (%fbar-remaining bar)))
      (if (fx= rem 1)
          (let ((woken '())
                (gen (%fbar-gen bar)))
            (%fbar-remaining-set! bar (%fbar-parties bar))
            (%fxatom-set-seq! gen (fx+ (##vector-ref gen 0) 1))
            (let drain ()
              (if (not (%wq-empty? wq))
                  (begin
                    (set! woken (cons (%wq-pop! wq) woken))
                    (drain))))
            (%spin-unlock! lock)
            (let wake ((ws woken))
              (if (pair? ws)
                  (let ((wfk (car ws)))
                    (%fk-val-set! wfk #f)
                    (%wake-fk! wfk)
                    (wake (cdr ws)))))
            (%free-fk! ctx fk)
            (if tc (%set-tc! tc))
            (##continuation-return raw-k #t))
          (begin
            (%fbar-remaining-set! bar (fx- rem 1))
            (%wq-push! wq fk)
            (%spin-unlock! lock)
            (%sched-switch-next! ctx))))))

(define (fiber-barrier-wait! bar)
  (if (not (fiber-barrier? bar))
      (error "fiber-barrier-wait!: expected fiber-barrier" bar))
  (cond
    ((fx= (%fbar-parties bar) 1)
     (%fxatom-add-acqrel! (%fbar-gen bar) 1)
     #t)
    ((%worker-ctx? (%carrier-wctx))
     (##continuation-capture %bar-park-cont! bar))
    (else
     (let ((lock (%fbar-lock bar))
           (gen (%fbar-gen bar))
           (wq (%fbar-wait-q bar))
           (leader? #f)
           (my-gen 0)
           (woken '()))
       (%spin-lock! lock)
       (set! my-gen (%fxatom-load-rlx gen))
       (let ((rem (%fbar-remaining bar)))
         (if (fx= rem 1)
             (begin
               (set! leader? #t)
               (%fbar-remaining-set! bar (%fbar-parties bar))
               (%fxatom-set-seq! gen (fx+ (##vector-ref gen 0) 1))
               (let drain ()
                 (if (not (%wq-empty? wq))
                     (begin
                       (set! woken (cons (%wq-pop! wq) woken))
                       (drain)))))
             (%fbar-remaining-set! bar (fx- rem 1))))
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

(define (%cv-wait-park-cont! raw-k cv mtx info)
  (let* ((ctx (%current-wctx))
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
    (fiber-mutex-unlock! mtx)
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
            (##continuation-return raw-k (fx= prev 3)))))))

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
       (fiber-mutex-lock! mtx)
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
;;; Poison-Free Single-Initialization Cell (fiber-once)
;;;
;;; State encoding:
;;;   0 = UNINIT, 1 = RUNNING (unique CAS winner), 2 = DONE
;;; If the winning initializer raises or unwinds non-locally, state rolls back
;;; to 0 and all parked waiters are woken so the next caller retries cleanly.

(define-type fiber-once
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000F
  constructor: %make-fiber-once
  predicate: fiber-once?
  (state  %fonce-state)
  (val    %fonce-val %fonce-val-set!)
  (lock   %fonce-lock)
  (wait-q %fonce-wait-q))

(define (make-fiber-once)
  (%make-fiber-once
   (%make-padded-fxatom 0)
   #f
   (%make-fxatom 0)
   (%make-wait-q #f #f)))

(define (fiber-once-done? once)
  (if (not (fiber-once? once))
      (error "fiber-once-done?: expected fiber-once" once))
  (fx= (%fxatom-load-acq (%fonce-state once)) 2))

(define (%once-wake-all! once val)
  (let ((lock (%fonce-lock once))
        (wq (%fonce-wait-q once))
        (woken '()))
    (%spin-lock! lock)
    (let drain ()
      (if (not (%wq-empty? wq))
          (begin
            (set! woken (cons (%wq-pop! wq) woken))
            (drain))))
    (%spin-unlock! lock)
    (let wake ((ws woken))
      (if (pair? ws)
          (let ((fk (car ws)))
            (%fk-val-set! fk val)
            (%wake-fk! fk)
            (wake (cdr ws)))))))

(define (%once-park-cont! raw-k once)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (%fonce-state once))
         (lock (%fonce-lock once))
         (wq (%fonce-wait-q once)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (%seq-cst-fence!)
    (if (not (fx= (%fxatom-load-seq state) 1))
        (begin
          (%spin-unlock! lock)
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (##continuation-return raw-k 'retry))
        (begin
          (%wq-push! wq fk)
          (%spin-unlock! lock)
          (%sched-switch-next! ctx)))))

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
           (if (fx= (%fxatom-cas-seq! state 0 1) 0)
               (let ((committed? #f)
                     (res #f))
                 (with-finally
                  (lambda ()
                    (set! res (thunk))
                    (%fonce-val-set! once res)
                    (%fxatom-set-seq! state 2)
                    (set! committed? #t)
                    (%once-wake-all! once #t)
                    res)
                  (lambda ()
                    (if (not committed?)
                        (begin
                          (%fxatom-set-seq! state 0)
                          (%once-wake-all! once #f))))))
               (loop)))
          (else
           (if (%worker-ctx? (%carrier-wctx))
               (##continuation-capture %once-park-cont! once)
               (thread-yield!))
           (loop)))))))

;;;----------------------------------------------------------------------------
;;; Lock-Free Countdown Latch (fiber-latch)
;;;
;;; Monotonic atomic countdown clamped at 0; crossing >0 -> 0 closes the
;;; broadcast unbuffered done-ch (composable with fiber-select & timeout:).

(define-type fiber-latch
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000010
  constructor: %make-fiber-latch
  predicate: fiber-latch?
  (count   %flatch-count)
  (done-ch %flatch-done-ch))

(define (make-fiber-latch initial-count)
  (if (or (not (fixnum? initial-count)) (fx< initial-count 0))
      (error "make-fiber-latch: expected non-negative fixnum count" initial-count))
  (let ((ch (make-fiber-channel 0)))
    (if (fx= initial-count 0)
        (fiber-channel-close! ch))
    (%make-fiber-latch (%make-padded-fxatom initial-count) ch)))

(define (fiber-latch-count latch)
  (if (not (fiber-latch? latch))
      (error "fiber-latch-count: expected fiber-latch" latch))
  (%fxatom-load-acq (%flatch-count latch)))

(define (fiber-latch-channel latch)
  (if (not (fiber-latch? latch))
      (error "fiber-latch-channel: expected fiber-latch" latch))
  (%flatch-done-ch latch))

(define (fiber-latch-count-down! latch #!optional (delta 1))
  (if (not (fiber-latch? latch))
      (error "fiber-latch-count-down!: expected fiber-latch" latch))
  (if (or (not (fixnum? delta)) (fx< delta 0))
      (error "fiber-latch-count-down!: expected non-negative fixnum delta" delta))
  (if (fx= delta 0)
      #f
      (let ((cnt (%flatch-count latch)))
        (let loop ()
          (let ((cur (%fxatom-load-acq cnt)))
            (if (fx= cur 0)
                #f
                (let ((nxt (if (fx<= cur delta) 0 (fx- cur delta))))
                  (if (fx= (%fxatom-cas-seq! cnt cur nxt) cur)
                      (if (fx= nxt 0)
                          (begin
                            (fiber-channel-close! (%flatch-done-ch latch))
                            #t)
                          #f)
                      (loop)))))))))

(define (fiber-latch-wait! latch)
  (if (not (fiber-latch? latch))
      (error "fiber-latch-wait!: expected fiber-latch" latch))
  (if (fx> (%fxatom-load-acq (%flatch-count latch)) 0)
      (fiber-recv! (%flatch-done-ch latch)))
  #!void)

;;;----------------------------------------------------------------------------
;;; Permit-Storing Event Notify (fiber-notify)
;;;
;;; Single-permit event notification supporting both `fiber-notify-one!` (stores
;;; at most one permit when no waiters are parked, or wakes one parked waiter)
;;; and `fiber-notify-waiters!` (wakes all currently parked waiters via monotonic
;;; broadcast generation without storing a lingering permit).

(define-type fiber-notify
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000016
  constructor: %make-fiber-notify
  predicate: fiber-notify?
  (mtx       %fnot-mtx)
  (cv        %fnot-cv)
  (stored    %fnot-stored    %fnot-stored-set!)
  (waiters   %fnot-waiters   %fnot-waiters-set!)
  (tickets   %fnot-tickets   %fnot-tickets-set!)
  (bcast-gen %fnot-bcast-gen %fnot-bcast-gen-set!))

(define (make-fiber-notify)
  (%make-fiber-notify (make-fiber-mutex) (make-fiber-condvar) #f 0 0 0))

(define (fiber-notify-one! n)
  (if (not (fiber-notify? n))
      (error "fiber-notify-one!: expected fiber-notify" n))
  (with-fiber-mutex
   (%fnot-mtx n)
   (lambda ()
     (if (fx< (%fnot-tickets n) (%fnot-waiters n))
         (begin
           (%fnot-tickets-set! n (fx+ (%fnot-tickets n) 1))
           (fiber-condvar-signal! (%fnot-cv n)))
         (%fnot-stored-set! n #t))))
  #!void)

(define (fiber-notify-waiters! n)
  (if (not (fiber-notify? n))
      (error "fiber-notify-waiters!: expected fiber-notify" n))
  (with-fiber-mutex
   (%fnot-mtx n)
   (lambda ()
     (if (fx> (%fnot-waiters n) 0)
         (begin
           (%fnot-bcast-gen-set! n (fx+ (%fnot-bcast-gen n) 1))
           (fiber-condvar-broadcast! (%fnot-cv n))))))
  #!void)

(define (fiber-notify-wait! n #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-notify? n))
      (error "fiber-notify-wait!: expected fiber-notify" n))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-notify-wait!: expected non-negative real timeout or #f" timeout-secs))
  (let ((mtx (%fnot-mtx n))
        (cv (%fnot-cv n))
        (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
    (with-fiber-mutex
     mtx
     (lambda ()
       (if (%fnot-stored n)
           (begin
             (%fnot-stored-set! n #f)
             #t)
           (let ((my-gen (%fnot-bcast-gen n))
                 (done? #f))
             (%fnot-waiters-set! n (fx+ (%fnot-waiters n) 1))
             (with-finally
              (lambda ()
                (let loop ()
                  (cond
                    ((fx> (%fnot-bcast-gen n) my-gen)
                     (set! done? #t)
                     (let ((w (fx- (%fnot-waiters n) 1)))
                       (%fnot-waiters-set! n w)
                       (if (fx> (%fnot-tickets n) w)
                           (%fnot-tickets-set! n w)))
                     #t)
                    ((fx> (%fnot-tickets n) 0)
                     (set! done? #t)
                     (%fnot-tickets-set! n (fx- (%fnot-tickets n) 1))
                     (%fnot-waiters-set! n (fx- (%fnot-waiters n) 1))
                     #t)
                    ((%fnot-stored n)
                     (set! done? #t)
                     (%fnot-stored-set! n #f)
                     (%fnot-waiters-set! n (fx- (%fnot-waiters n) 1))
                     #t)
                    (deadline
                     (let ((rem (- deadline (real-time))))
                       (if (<= rem 0.0)
                           (begin
                             (set! done? #t)
                             (let ((w (fx- (%fnot-waiters n) 1)))
                               (%fnot-waiters-set! n w)
                               (if (fx> (%fnot-tickets n) w)
                                   (begin
                                     (%fnot-tickets-set! n w)
                                     (%fnot-stored-set! n #t))))
                             timeout-val)
                           (begin
                             (fiber-condvar-wait! cv mtx rem)
                             (loop)))))
                    (else
                     (fiber-condvar-wait! cv mtx)
                     (loop)))))
              (lambda ()
                (if (not done?)
                    (let ((w (fx- (%fnot-waiters n) 1)))
                      (%fnot-waiters-set! n w)
                      (if (fx> (%fnot-tickets n) w)
                          (begin
                            (%fnot-tickets-set! n w)
                            (%fnot-stored-set! n #t)))))))))))))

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

;;;============================================================================

;;; File: "sync.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Structured Async Tasks (fiber-async / fiber-await), Lock-Free Counting
;;; Semaphore (fiber-semaphore), Mutual Exclusion Lock (fiber-mutex),
;;; Writer-Fair Read-Write Lock (fiber-rwlock), Reusable Multi-Generation
;;; Barrier (fiber-barrier), Structured Timeout Scope (with-nursery-timeout),
;;; and Structured Parallel Combinators (fiber-join-all / fiber-race).

;;;----------------------------------------------------------------------------
;;; Structured Async Tasks (Broadcast Result/Exception Handle + Select Channel)

(define-type fiber-task
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000008
  constructor: %make-fiber-task
  predicate: fiber-task?
  (state   %ftask-state)                  ;; fxatom: 0=RUNNING, 1=OK, 2=ERR
  (val     %ftask-val %ftask-val-set!)    ;; result value or captured exception
  (done-ch %ftask-done-ch))               ;; unbuffered broadcast channel closed on finish

(define (fiber-async thunk #!optional (nursery #f))
  (if (not (procedure? thunk))
      (error "fiber-async: expected procedure" thunk))
  (if (and nursery (not (nursery? nursery)))
      (error "fiber-async: expected nursery or #f" nursery))
  (let* ((done-ch (make-fiber-channel 0))
         (state (%make-fxatom 0))
         (task (%make-fiber-task state #f done-ch)))
    (fiber-spawn
     (lambda ()
       (let ((ok? #f)
             (out #f))
         (with-exception-catcher
          (lambda (e)
            (%ftask-val-set! task e)
            (%fxatom-set-seq! state 2)
            (fiber-channel-close! done-ch)
            (if nursery (raise e)))
          (lambda ()
            (set! out (thunk))
            (set! ok? #t)))
         (if ok?
             (begin
               (%ftask-val-set! task out)
               (%fxatom-set-seq! state 1)
               (fiber-channel-close! done-ch)))))
     nursery)
    task))

(define (fiber-task-done? task)
  (if (not (fiber-task? task))
      (error "fiber-task-done?: expected fiber-task" task))
  (not (fx= (%fxatom-load-acq (%ftask-state task)) 0)))

(define (fiber-task-channel task)
  (if (not (fiber-task? task))
      (error "fiber-task-channel: expected fiber-task" task))
  (%ftask-done-ch task))

(define (fiber-await task)
  (if (not (fiber-task? task))
      (error "fiber-await: expected fiber-task" task))
  (let ((st (%fxatom-load-acq (%ftask-state task))))
    (if (fx= st 0)
        (begin
          (fiber-recv! (%ftask-done-ch task))
          (set! st (%fxatom-load-acq (%ftask-state task)))))
    (if (fx= st 1)
        (%ftask-val task)
        (raise (%ftask-val task)))))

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
;;; Reusable Multi-Generation Fiber Barrier (Exact Single-Leader Election)

(define-type fiber-barrier
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000B
  constructor: %make-fiber-barrier
  predicate: fiber-barrier?
  (parties   %fbar-parties)                     ;; fixnum >= 1
  (remaining %fbar-remaining %fbar-remaining-set!) ;; fixnum 1..parties
  (gen       %fbar-gen)                         ;; 128B-padded fxatom generation
  (lock      %fbar-lock)                        ;; fxatom spinlock
  (wait-q    %fbar-wait-q))                     ;; intrusive %wait-q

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
;;; Structured Timeout Scope (with-nursery-timeout)
;;;
;;; Arms a scheduler min-heap timer that calls `(nursery-cancel! n)` if the
;;; nursery (including all joined child fibers) has not completed within
;;; `seconds`, and disarms the timer in O(1) on normal or exceptional exit.

(define (with-nursery-timeout seconds proc)
  (if (or (not (real? seconds)) (< seconds 0))
      (error "with-nursery-timeout: expected non-negative real seconds" seconds))
  (if (not (procedure? proc))
      (error "with-nursery-timeout: expected procedure" proc))
  (let ((tnode #f))
    (with-finally
     (lambda ()
       (with-nursery
        (lambda (n)
          (if (= seconds 0)
              (nursery-cancel! n)
              (set! tnode (%timer-schedule! (%nursery-sched n)
                                            (+ (real-time) seconds)
                                            'cancel
                                            n)))
          (proc n))))
     (lambda ()
       (if tnode (%timer-cancel! tnode))))))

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
                ;; Writer raced in; restore queued readers under lock.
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
;;; Structured Parallel Combinators (fiber-join-all / fiber-race)

;; Run a list of thunks concurrently inside a structured nursery and return
;; their results as a list in exact input order. First error cancels siblings
;; and propagates cleanly.
(define (fiber-join-all thunks)
  (let ((count
         (let chk ((xs thunks) (n 0))
           (cond
             ((null? xs) n)
             ((and (pair? xs) (procedure? (car xs)))
              (chk (cdr xs) (fx+ n 1)))
             (else
              (error "fiber-join-all: expected proper list of procedures" thunks))))))
    (if (fx= count 0)
        '()
        (let ((results (make-vector count #f)))
          (with-nursery
           (lambda (nurs)
             (let lp ((xs thunks) (i 0))
               (if (pair? xs)
                   (let ((fn (car xs))
                         (idx i))
                     (fiber-spawn
                      (lambda ()
                        (vector-set! results idx (fn)))
                      nurs)
                     (lp (cdr xs) (fx+ i 1)))))))
          (let to-list ((i (fx- count 1)) (acc '()))
            (if (fx< i 0)
                acc
                (to-list (fx- i 1) (cons (vector-ref results i) acc))))))))

;; Run a non-empty list of thunks concurrently inside a structured nursery,
;; returning the value of the first branch to succeed and automatically
;; signalling nursery cancellation to sibling branches. If every branch raises
;; an exception, re-raises the first captured error.
(define (fiber-race thunks)
  (let ((count
         (let chk ((xs thunks) (n 0))
           (cond
             ((null? xs) n)
             ((and (pair? xs) (procedure? (car xs)))
              (chk (cdr xs) (fx+ n 1)))
             (else
              (error "fiber-race: expected non-empty proper list of procedures" thunks))))))
    (if (fx= count 0)
        (error "fiber-race: expected non-empty proper list of procedures" thunks))
    (let ((won (%make-fxatom 0))
          (win-val #f)
          (err-set (%make-fxatom 0))
          (first-err #f))
      (with-nursery
       (lambda (nurs)
         (let lp ((xs thunks))
           (if (pair? xs)
               (let ((fn (car xs)))
                 (fiber-spawn
                  (lambda ()
                    (let ((ok? #f)
                          (val #f))
                      (with-exception-catcher
                       (lambda (e)
                         (if (fx= (%fxatom-cas-seq! err-set 0 1) 0)
                             (set! first-err e)))
                       (lambda ()
                         (set! val (fn))
                         (set! ok? #t)))
                      (if ok?
                          (if (fx= (%fxatom-cas-seq! won 0 1) 0)
                              (begin
                                (set! win-val val)
                                (nursery-cancel! nurs))))))
                  nurs)
                 (lp (cdr xs)))))))
      (if (fx= (%fxatom-load-acq won) 1)
          win-val
          (raise first-err)))))

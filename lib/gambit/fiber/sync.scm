;;;============================================================================

;;; File: "sync.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Structured Async Tasks (fiber-async / fiber-await) & Lock-Free Counting
;;; Semaphore (make-fiber-semaphore / fiber-semaphore-acquire! / release!)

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

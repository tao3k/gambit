;;;============================================================================

;;; File: "locks-oneshot-sem.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; SMP Oneshot, Semaphore, RWLock, Notify, Latch, Once, & Barrier Stress Tests

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p))))
  (run-fibers
   (lambda ()
     ;; 1. Recv-park-then-send direct handoff (including #f payload)
     (let ((os (make-fiber-oneshot))
           (got 'unset))
       (with-nursery
        (lambda (nu)
          (fiber-spawn (lambda () (set! got (fiber-oneshot-recv! os))) nu)
          (fiber-yield)
          (test-equal #t (fiber-oneshot-send! os #f))))
       (test-equal #f got))

     ;; 2. Recv-park-then-close wakes parked receiver with #!eof
     (let ((os (make-fiber-oneshot))
           (got 'unset))
       (with-nursery
        (lambda (nu)
          (fiber-spawn (lambda () (set! got (fiber-oneshot-recv! os))) nu)
          (fiber-yield)
          (test-equal #t (fiber-oneshot-close! os))))
       (test-equal #!eof got)
       (test-equal #t (fiber-oneshot-closed? os)))

     ;; 3. Multi-core SMP oneshot race stress (400 send-vs-recv + 200 send-vs-close-vs-recv)
     (let ((sum (make-atomic-fxbox 0))
           (race-ok (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 400)
                (let ((os (make-fiber-oneshot)))
                  (fiber-spawn (lambda () (fiber-oneshot-send! os i)) nu)
                  (fiber-spawn (lambda () (atomic-fxbox+/fetch! sum (fiber-oneshot-recv! os))) nu)
                  (lp (fx+ i 1)))))
          (let lp2 ((i 0))
            (if (fx< i 200)
                (let ((os (make-fiber-oneshot))
                      (s-won (make-atomic-fxbox 0))
                      (c-won (make-atomic-fxbox 0)))
                  (fiber-spawn (lambda () (if (fiber-oneshot-send! os 'val) (atomic-fxbox-set! s-won 1))) nu)
                  (fiber-spawn (lambda () (if (fiber-oneshot-close! os) (atomic-fxbox-set! c-won 1))) nu)
                  (fiber-spawn
                   (lambda ()
                     (let ((v (fiber-oneshot-recv! os)))
                       (if (or (eq? v 'val) (eof-object? v))
                           (atomic-fxbox+/fetch! race-ok 1))))
                   nu)
                  (lp2 (fx+ i 1)))))))
       (test-equal 79800 (atomic-fxbox-ref sum))
       (test-equal 200 (atomic-fxbox-ref race-ok)))

     ;; 4. High-contention waiter-bit-in-state fiber-mutex SMP stress (12 fibers x 1000 ops)
     (let ((mtx (make-fiber-mutex))
           (ctr 0))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 12)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let jlp ((j 0))
                       (if (fx< j 1000)
                           (begin
                             (fiber-mutex-lock! mtx)
                             (set! ctr (fx+ ctr 1))
                             (fiber-mutex-unlock! mtx)
                             (jlp (fx+ j 1))))))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 12000 ctr))

     ;; 5. Waiter-bit-in-state fiber-semaphore SMP contention & batch release stress
     (let ((sem (make-fiber-semaphore 3))
           (active (make-atomic-fxbox 0))
           (max-active (make-atomic-fxbox 0))
           (done (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 12)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let jlp ((j 0))
                       (if (fx< j 250)
                           (begin
                             (fiber-semaphore-acquire! sem)
                             (let ((now (fx+ (atomic-fxbox+/fetch! active 1) 1)))
                               (let upd ()
                                 (let ((m (atomic-fxbox-ref max-active)))
                                   (if (and (fx> now m)
                                            (not (fx= (atomic-fxbox-compare-and-swap! max-active m now) m)))
                                       (upd)))))
                             (if (fx= (fxand j 7) 0) (fiber-yield))
                             (atomic-fxbox+/fetch! active -1)
                             (fiber-semaphore-release! sem 1)
                             (atomic-fxbox+/fetch! done 1)
                             (jlp (fx+ j 1))))))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 3000 (atomic-fxbox-ref done))
       (test-equal 0 (atomic-fxbox-ref active))
       (test-equal #t (fx<= (atomic-fxbox-ref max-active) 3)))

     ;; Batch permit release with leftover conservation (0 -> 8 waiters -> release 3 + 7 => 2 leftover)
     (let ((sem (make-fiber-semaphore 0))
           (woken (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 8)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (fiber-semaphore-acquire! sem)
                     (atomic-fxbox+/fetch! woken 1))
                   nu)
                  (lp (fx+ i 1)))))
          (fiber-sleep! 0.005)
          (fiber-semaphore-release! sem 3)
          (fiber-yield)
          (fiber-semaphore-release! sem 7)))
       (test-equal 8 (atomic-fxbox-ref woken))
       (test-equal #t (fiber-semaphore-try-acquire! sem))
       (test-equal #t (fiber-semaphore-try-acquire! sem))
       (test-equal #f (fiber-semaphore-try-acquire! sem)))

     ;; 6. Waiter-bit-in-state writer-fair fiber-rwlock SMP contention & exclusion stress
     (let ((rw (make-fiber-rwlock))
           (readers (make-atomic-fxbox 0))
           (writers (make-atomic-fxbox 0))
           (bad (make-atomic-fxbox 0))
           (r-ops (make-atomic-fxbox 0))
           (w-ops (make-atomic-fxbox 0)))
       ;; Unlock-when-unlocked error checks
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-unlock! rw) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-unlock! rw) #f)))
       (with-nursery
        (lambda (nu)
          (let rlp ((i 0))
            (if (fx< i 8)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let jlp ((j 0))
                       (if (fx< j 200)
                           (begin
                             (fiber-rwlock-read-lock! rw)
                             (atomic-fxbox+/fetch! readers 1)
                             (if (fx> (atomic-fxbox-ref writers) 0)
                                 (atomic-fxbox+/fetch! bad 1))
                             (if (fx= (fxand j 7) 0) (fiber-yield))
                             (atomic-fxbox+/fetch! readers -1)
                             (fiber-rwlock-read-unlock! rw)
                             (atomic-fxbox+/fetch! r-ops 1)
                             (jlp (fx+ j 1))))))
                   nu)
                  (rlp (fx+ i 1)))))
          (let wlp ((i 0))
            (if (fx< i 4)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let jlp ((j 0))
                       (if (fx< j 150)
                           (begin
                             (fiber-rwlock-write-lock! rw)
                             (let ((w-now (fx+ (atomic-fxbox+/fetch! writers 1) 1)))
                               (if (or (fx> w-now 1) (fx> (atomic-fxbox-ref readers) 0))
                                   (atomic-fxbox+/fetch! bad 1)))
                             (if (fx= (fxand j 3) 0) (fiber-yield))
                             (atomic-fxbox+/fetch! writers -1)
                             (fiber-rwlock-write-unlock! rw)
                             (atomic-fxbox+/fetch! w-ops 1)
                             (jlp (fx+ j 1))))))
                   nu)
                  (wlp (fx+ i 1)))))))
       (test-equal 0 (atomic-fxbox-ref bad))
       (test-equal 1600 (atomic-fxbox-ref r-ops))
       (test-equal 600 (atomic-fxbox-ref w-ops))
       ;; Lock is cleanly free after stress
       (test-equal #t (fiber-rwlock-try-write-lock! rw))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-unlock! rw) #f)))
       (fiber-rwlock-write-unlock! rw))

     ;; 7. Lock-free 3-state fiber-notify: stored permit, broadcast, timeout-vs-notify zero-loss
     (let ((n (make-fiber-notify)))
       ;; notify-waiters! on empty stores NO permit
       (fiber-notify-waiters! n)
       (test-equal 'to (fiber-notify-wait! n 0 'to))
       ;; notify-one! coalesces at most 1 permit; notify-waiters! preserves stored permit
       (fiber-notify-one! n)
       (fiber-notify-one! n)
       (fiber-notify-waiters! n)
       (test-equal #t (fiber-notify-wait! n 0 'to))
       (test-equal 'to (fiber-notify-wait! n 0 'to))
       ;; Broadcast wakes all 8 parked waiters without storing a lingering permit
       (let ((ready (make-atomic-fxbox 0))
             (woken (make-atomic-fxbox 0)))
         (with-nursery
          (lambda (nu)
            (let lp ((i 0))
              (if (fx< i 8)
                  (begin
                    (fiber-spawn
                     (lambda ()
                       (atomic-fxbox+/fetch! ready 1)
                       (if (eq? (fiber-notify-wait! n 2.0 'to) #t)
                           (atomic-fxbox+/fetch! woken 1)))
                     nu)
                    (lp (fx+ i 1)))))
            (let spin ()
              (if (fx< (atomic-fxbox-ref ready) 8)
                  (begin (fiber-yield) (spin))))
            (fiber-sleep! 0.005)
            (fiber-notify-waiters! n)))
         (test-equal 8 (atomic-fxbox-ref woken))
         (test-equal 'to (fiber-notify-wait! n 0 'to))))

     ;; Timeout-vs-notify-one! zero lost permit race stress (60 rounds)
     (let ((ok-rounds 0))
       (let rlp ((r 0))
         (if (fx< r 60)
             (let ((n (make-fiber-notify))
                   (got #f))
               (with-nursery
                (lambda (nu)
                  (fiber-spawn (lambda () (set! got (fiber-notify-wait! n 0.001 'to))) nu)
                  (fiber-spawn (lambda () (fiber-yield) (fiber-notify-one! n)) nu)))
               (if (or (eq? got #t)
                       (eq? (fiber-notify-wait! n 0 'miss) #t))
                   (set! ok-rounds (fx+ ok-rounds 1)))
               (rlp (fx+ r 1)))))
       (test-equal 60 ok-rounds))

     ;; 8. Lazy done-ch + single-waiter fiber-latch stress & late channel close
     (let ((l0 (make-fiber-latch 0)))
       (test-equal 0 (fiber-latch-count l0))
       (fiber-latch-wait! l0)
       (let ((ch0 (fiber-latch-channel l0)))
         (test-equal #t (fiber-channel-closed? ch0))
         (test-equal 'done (fiber-select (recv: ch0 (_) 'done) (default: 'open)))))

     (let ((l1 (make-fiber-latch 5))
           (woken #f))
       (with-nursery
        (lambda (nu)
          (fiber-spawn (lambda () (fiber-latch-wait! l1) (set! woken #t)) nu)
          (fiber-yield)
          (test-equal #f (fiber-latch-count-down! l1 2))
          (test-equal 3 (fiber-latch-count l1))
          (test-equal #t (fiber-latch-count-down! l1 10))
          (test-equal #f (fiber-latch-count-down! l1 1))))
       (test-equal #t woken)
       (test-equal 0 (fiber-latch-count l1))
       ;; Late materialization after single-waiter completion is immediately closed
       (let ((ch1 (fiber-latch-channel l1)))
         (test-equal #t (fiber-channel-closed? ch1))))

     ;; Multi-waiter broadcast on lazy fiber-latch across SMP workers
     (let ((lm (make-fiber-latch 12))
           (done-w (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let wlp ((i 0))
            (if (fx< i 8)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (fiber-latch-wait! lm)
                     (atomic-fxbox+/fetch! done-w 1))
                   nu)
                  (wlp (fx+ i 1)))))
          (let clp ((i 0))
            (if (fx< i 12)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (fiber-yield)
                     (fiber-latch-count-down! lm 1))
                   nu)
                  (clp (fx+ i 1)))))))
       (test-equal 8 (atomic-fxbox-ref done-w))
       (test-equal 0 (fiber-latch-count lm)))

     ;; 9. Wait-free fiber-once-try-get (uninit, rollback, #f payload, committed)
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-try-get 'bad) #f)))
     (let ((o1 (make-fiber-once)))
       (test-equal #f (fiber-once-try-get o1))
       (test-equal 'unset (fiber-once-try-get o1 'unset))
       ;; Faulting init rolls back cleanly; try-get still returns default
       (test-equal 'err (with-exception-catcher (lambda (e) e)
                          (lambda () (fiber-once-call! o1 (lambda () (raise 'err))))))
       (test-equal 'unset (fiber-once-try-get o1 'unset))
       ;; Commit #f payload (distinguishable from custom default)
       (test-equal #f (fiber-once-call! o1 (lambda () #f)))
       (test-equal #t (fiber-once-done? o1))
       (test-equal #f (fiber-once-try-get o1 'unset)))

     ;; 10. 4-state waiter-bit fiber-once contended SMP commit & poison-free rollback stress
     (let ((o-stress (make-fiber-once))
           (attempts (make-atomic-fxbox 0))
           (errs (make-atomic-fxbox 0))
           (sum (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 12)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let retry ()
                       (let ((r (with-exception-catcher
                                 (lambda (e)
                                   (atomic-fxbox+/fetch! errs 1)
                                   'failed)
                                 (lambda ()
                                   (fiber-once-call!
                                    o-stress
                                    (lambda ()
                                      (let ((k (fx+ (atomic-fxbox+/fetch! attempts 1) 1)))
                                        (fiber-yield)
                                        (if (fx<= k 2)
                                            (raise 'transient)
                                            777))))))))
                         (if (eq? r 'failed)
                             (retry)
                             (atomic-fxbox+/fetch! sum r)))))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 3 (atomic-fxbox-ref attempts))
       (test-equal 2 (atomic-fxbox-ref errs))
       (test-equal 9324 (atomic-fxbox-ref sum))
       (test-equal 777 (fiber-once-try-get o-stress 'unset)))

     ;; 11. FIFO multi-permit waiter-bit fiber-semaphore & available-permits
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-available-permits 'bad) #f)))
     (let ((sem (make-fiber-semaphore 4)))
       (test-equal 4 (fiber-semaphore-available-permits sem))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-try-acquire! sem -1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-acquire! sem -1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-semaphore sem (lambda () 1) -1) #f)))
       ;; Zero-permit acquire is a no-op
       (test-equal #t (fiber-semaphore-try-acquire! sem 0))
       (test-equal #t (fiber-semaphore-acquire! sem 0))
       (test-equal 4 (fiber-semaphore-available-permits sem))
       ;; Uncontended multi-permit try-acquire / with-fiber-semaphore
       (test-equal #t (fiber-semaphore-try-acquire! sem 3))
       (test-equal 1 (fiber-semaphore-available-permits sem))
       (test-equal #f (fiber-semaphore-try-acquire! sem 2))
       (fiber-semaphore-release! sem 3)
       (test-equal 4 (fiber-semaphore-available-permits sem))
       (test-equal 'ok (with-fiber-semaphore sem
                         (lambda ()
                           (test-equal 1 (fiber-semaphore-available-permits sem))
                           'ok)
                         3))
       (test-equal 4 (fiber-semaphore-available-permits sem))
       ;; Strict FIFO zero-starvation: hold 2, waiter A asks for 3 (parks with 2 banked),
       ;; try-acquire(1) MUST return #f (no line-cutting!), waiter B asks for 1 (parks behind A).
       ;; Releasing 1 wakes A (holding 3), NOT B; releasing 1 more wakes B.
       (test-equal #t (fiber-semaphore-try-acquire! sem 2))
       (test-equal 2 (fiber-semaphore-available-permits sem))
       (let ((a-entered (make-fiber-oneshot))
             (a-got (make-fiber-oneshot))
             (b-entered (make-fiber-oneshot))
             (b-got (make-fiber-oneshot))
             (order '())
             (cutter-res 'unset))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! a-entered #t)
               (fiber-semaphore-acquire! sem 3)
               (set! order (cons 'A order))
               (fiber-oneshot-send! a-got #t)
               (fiber-semaphore-release! sem 3))
             nu)
            (fiber-oneshot-recv! a-entered)
            ;; Spin until A has parked (available-permits drops to 0 when wait-bit is set)
            (let wait-a ()
              (if (fx> (fiber-semaphore-available-permits sem) 0)
                  (begin (fiber-yield) (wait-a))))
            ;; Cutter MUST fail even though 2 permits are banked for A
            (set! cutter-res (fiber-semaphore-try-acquire! sem 1))
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! b-entered #t)
               (fiber-semaphore-acquire! sem 1)
               (set! order (cons 'B order))
               (fiber-oneshot-send! b-got #t)
               (fiber-semaphore-release! sem 1))
             nu)
            (fiber-oneshot-recv! b-entered)
            (fiber-yield)
            ;; Release 1 -> banked becomes 3 -> A wakes first, holds 3, releases 3 -> wakes B!
            (fiber-semaphore-release! sem 1)
            (fiber-oneshot-recv! a-got)
            (fiber-oneshot-recv! b-got)
            ;; Release our final held permit
            (fiber-semaphore-release! sem 1)))
         (test-equal #f cutter-res)
         (test-equal '(A B) (reverse order))
         (test-equal 4 (fiber-semaphore-available-permits sem))))

     ;; Multi-permit SMP conservation stress (cap=5, mixed 1/2/3 permit acquisitions across 12 fibers)
     (let ((sem (make-fiber-semaphore 5))
           (active (make-atomic-fxbox 0))
           (max-active (make-atomic-fxbox 0))
           (ops (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 12)
                (let ((need (fx+ 1 (fxmodulo i 3))))
                  (fiber-spawn
                   (lambda ()
                     (let jlp ((j 0))
                       (if (fx< j 120)
                           (begin
                             (with-fiber-semaphore
                              sem
                              (lambda ()
                                (let ((now (fx+ (atomic-fxbox+/fetch! active need) need)))
                                  (let upd ()
                                    (let ((m (atomic-fxbox-ref max-active)))
                                      (if (and (fx> now m)
                                               (not (fx= (atomic-fxbox-compare-and-swap! max-active m now) m)))
                                          (upd)))))
                                (if (fx= (fxand j 7) 0) (fiber-yield))
                                (atomic-fxbox+/fetch! active (fx- 0 need)))
                              need)
                             (atomic-fxbox+/fetch! ops 1)
                             (jlp (fx+ j 1))))))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 1440 (atomic-fxbox-ref ops))
       (test-equal 0 (atomic-fxbox-ref active))
       (test-equal #t (fx<= (atomic-fxbox-ref max-active) 5))
       (test-equal 5 (fiber-semaphore-available-permits sem)))

     ;; 12. Leader zero-capture multi-generation fiber-barrier SMP stress (8 parties x 100 gens)
     (let ((bar (make-fiber-barrier 8))
           (leaders (make-atomic-fxbox 0))
           (arrivals (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 8)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let glp ((g 0))
                       (if (fx< g 100)
                           (begin
                             (if (fx= (fxand (fx+ i g) 7) 0) (fiber-yield))
                             (if (fiber-barrier-wait! bar)
                                 (atomic-fxbox+/fetch! leaders 1))
                             (atomic-fxbox+/fetch! arrivals 1)
                             (glp (fx+ g 1))))))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 100 (atomic-fxbox-ref leaders))
       (test-equal 800 (atomic-fxbox-ref arrivals)))

     ;; 13. Dekker lock-free timed fiber-oneshot-recv-timeout! & timer heap compaction
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-oneshot-recv-timeout! 'bad 0.1) #f)))
     (let ((os (make-fiber-oneshot)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-oneshot-recv-timeout! os -1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-oneshot-recv-timeout! os 'bad) #f)))
       ;; Zero-timeout & real-timeout leave oneshot cleanly reusable in EMPTY(0)
       (test-equal 'to0 (fiber-oneshot-recv-timeout! os 0 'to0))
       (test-equal 'to1 (fiber-oneshot-recv-timeout! os 0.005 'to1))
       ;; Reuse after timeout: send #f payload and receive it accurately
       (test-equal #t (fiber-oneshot-send! os #f))
       (test-equal #f (fiber-oneshot-recv-timeout! os 1.0 'to-never))
       (test-equal #f (fiber-oneshot-recv-timeout! os 0 'to-never)))

     ;; Closed oneshot returns #!eof immediately via recv-timeout!
     (let ((osc (make-fiber-oneshot)))
       (test-equal #t (fiber-oneshot-close! osc))
       (test-equal #!eof (fiber-oneshot-recv-timeout! osc 0 'to))
       (test-equal #!eof (fiber-oneshot-recv-timeout! osc 1.0 'to)))

     ;; Concurrent park-then-send & park-then-close on recv-timeout! + timer compaction burst
     (let ((ok-burst (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 200)
                (let ((os (make-fiber-oneshot))
                      (started (make-fiber-oneshot)))
                  (fiber-spawn
                   (lambda ()
                     (fiber-oneshot-send! started #t)
                     (let ((v (fiber-oneshot-recv-timeout! os 10.0 'to)))
                       (if (fx= v i) (atomic-fxbox+/fetch! ok-burst 1))))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (fiber-oneshot-recv! started)
                     (fiber-oneshot-send! os i))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 200 (atomic-fxbox-ref ok-burst)))

     ;; Live timer fires accurately right after 200 cancelled long-deadline timers compacted
     (let ((os-live (make-fiber-oneshot)))
       (test-equal 'live-fired (fiber-oneshot-recv-timeout! os-live 0.01 'live-fired)))

     ;; Dekker race stress: 120 rounds of tight 0.0003s timeout racing concurrent send!
     ;; Every round MUST either receive 77 directly OR time out and then observe 77 via recv!.
     (let ((race-ok 0))
       (let rlp ((r 0))
         (if (fx< r 120)
             (let ((os (make-fiber-oneshot))
                   (got 'unset))
               (with-nursery
                (lambda (nu)
                  (fiber-spawn
                   (lambda () (set! got (fiber-oneshot-recv-timeout! os 0.0003 'to)))
                   nu)
                  (fiber-spawn
                   (lambda () (if (fx= (fxand r 1) 0) (fiber-yield)) (fiber-oneshot-send! os 77))
                   nu)))
               (cond
                 ((eq? got 77)
                  (set! race-ok (fx+ race-ok 1)))
                 ((eq? got 'to)
                  ;; Oneshot cleanly reverted to EMPTY(0), so sender's 77 is still preserved!
                  (if (eq? (fiber-oneshot-recv! os) 77)
                      (set! race-ok (fx+ race-ok 1)))))
               (rlp (fx+ r 1)))))
       (test-equal 120 race-ok))
)
   workers: w))

;;;============================================================================

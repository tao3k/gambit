;;;============================================================================

;;; File: "locks-timeout-stress.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; SMP Timed Semaphore, Mutex, Latch, RWLock, Once, & Barrier Race Stress Tests

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p))))
  (run-fibers
   (lambda ()
     ;; 14. Timed FIFO multi-permit fiber-semaphore-acquire-timeout! & head-of-line cascade
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-acquire-timeout! 'bad 0.1) #f)))
     (let ((sem (make-fiber-semaphore 4)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-acquire-timeout! sem -1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-acquire-timeout! sem 'bad) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-acquire-timeout! sem 0.1 -1) #f)))
       ;; Zero-count no-op & uncontended fast acquire
       (test-equal #t (fiber-semaphore-acquire-timeout! sem 0 0 'to))
       (test-equal #t (fiber-semaphore-acquire-timeout! sem 0 2 'to))
       (test-equal 2 (fiber-semaphore-available-permits sem))
       ;; Zero-timeout miss when insufficient permits
       (test-equal 'to0 (fiber-semaphore-acquire-timeout! sem 0 3 'to0))
       ;; Head-of-line timeout cascade: A(need=3, 15ms timeout) parks with banked=2,
       ;; B(need=1, untimed) parks behind A; when A times out, cascade immediately wakes B!
       (let ((a-res 'unset)
             (b-got #f)
             (b-entered (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (set! a-res (fiber-semaphore-acquire-timeout! sem 0.015 3 'timed-out)))
             nu)
            ;; Wait until A has parked and raised wait-bit (available-permits -> 0)
            (let wait-a ()
              (if (fx> (fiber-semaphore-available-permits sem) 0)
                  (begin (fiber-yield) (wait-a))))
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! b-entered #t)
               (fiber-semaphore-acquire! sem 1)
               (set! b-got #t)
               (fiber-semaphore-release! sem 1))
             nu)
            (fiber-oneshot-recv! b-entered)))
         (test-equal 'timed-out a-res)
         (test-equal #t b-got)
         (test-equal 2 (fiber-semaphore-available-permits sem)))
       ;; Release our initial 2 held permits -> full 4 conserved
       (fiber-semaphore-release! sem 2)
       (test-equal 4 (fiber-semaphore-available-permits sem)))

     ;; Timed semaphore SMP race stress: 80 rounds racing tight timeout vs release!
     ;; Verifies exact permit conservation (zero leaked permits) every single round.
     (let ((sem-race-ok 0))
       (let rlp ((r 0))
         (if (fx< r 80)
             (let ((sem (make-fiber-semaphore 0))
                   (got 'unset))
               (with-nursery
                (lambda (nu)
                  (fiber-spawn
                   (lambda ()
                     (set! got (fiber-semaphore-acquire-timeout! sem 0.0004 2 'to))
                     (if (eq? got #t)
                         (fiber-semaphore-release! sem 2)))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand r 1) 0) (fiber-yield))
                     (fiber-semaphore-release! sem 2))
                   nu)))
               (if (and (or (eq? got #t) (eq? got 'to))
                        (fx= (fiber-semaphore-available-permits sem) 2))
                   (set! sem-race-ok (fx+ sem-race-ok 1)))
               (rlp (fx+ r 1)))))
       (test-equal 80 sem-race-ok))

     ;; 15. Multi-worker sharded timer wheel concurrent sleep + cancel stress
     (let ((shard-done (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 12)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (fiber-sleep! 0.005)
                     (let ((os (make-fiber-oneshot)))
                       (fiber-oneshot-recv-timeout! os 0.003 'to))
                     (atomic-fxbox+/fetch! shard-done 1))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 12 (atomic-fxbox-ref shard-done)))

     ;; 16. Timed wait-bit fiber-mutex-lock-timeout!: validation, fast path, timeout +
     ;;     unlink preserving wait-bit for live follower, timely handoff, and 60-round race
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-lock-timeout! 'bad 0.1) #f)))
     (let ((m (make-fiber-mutex)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-lock-timeout! m -1) #f)))
       (test-equal #t (fiber-mutex-lock-timeout! m 0 'to))
       (test-equal 'to0 (fiber-mutex-lock-timeout! m 0 'to0))
       ;; While holder holds m: timed waiter A times out (unlinks), untimed follower B
       ;; stays queued and MUST receive ownership cleanly when holder unlocks!
       (let ((a-res 'unset)
             (b-got #f)
             (a-done (make-fiber-oneshot))
             (b-ready (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (set! a-res (fiber-mutex-lock-timeout! m 0.005 'to-a))
               (fiber-oneshot-send! a-done #t))
             nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! b-ready #t)
               (fiber-mutex-lock! m)
               (set! b-got #t)
               (fiber-mutex-unlock! m))
             nu)
            (fiber-oneshot-recv! a-done)
            (fiber-oneshot-recv! b-ready)
            (fiber-yield)
            (fiber-mutex-unlock! m)))
         (test-equal 'to-a a-res)
         (test-equal #t b-got))
       ;; Timely unlock handoff to parked timed waiter
       (fiber-mutex-lock! m)
       (let ((got 'unset)
             (ready (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! ready #t)
               (set! got (fiber-mutex-lock-timeout! m 2.0 'to-never))
               (if (eq? got #t) (fiber-mutex-unlock! m)))
             nu)
            (fiber-oneshot-recv! ready)
            (fiber-yield)
            (fiber-mutex-unlock! m)))
         (test-equal #t got))
       ;; Mutex is cleanly unlocked afterwards
       (test-equal #t (fiber-mutex-try-lock! m))
       (fiber-mutex-unlock! m))

     ;; 60-round tight contention race: unlock vs short timed lock + live follower
     ;; Verifies strict mutual exclusion (active <= 1) and zero leaked ownership!
     (let ((mtx-race-ok 0))
       (let rlp ((r 0))
         (if (fx< r 60)
             (let ((m (make-fiber-mutex))
                   (active (make-atomic-fxbox 0))
                   (violated (make-atomic-fxbox 0))
                   (b-got (make-atomic-fxbox 0)))
               (fiber-mutex-lock! m)
               (with-nursery
                (lambda (nu)
                  (fiber-spawn
                   (lambda ()
                     (if (eq? (fiber-mutex-lock-timeout! m 0.0004 'to) #t)
                         (begin
                           (if (not (fx= (atomic-fxbox+/fetch! active 1) 0))
                               (atomic-fxbox+/fetch! violated 1))
                           (atomic-fxbox-/fetch! active 1)
                           (fiber-mutex-unlock! m))))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (fiber-mutex-lock! m)
                     (if (not (fx= (atomic-fxbox+/fetch! active 1) 0))
                         (atomic-fxbox+/fetch! violated 1))
                     (atomic-fxbox-/fetch! active 1)
                     (atomic-fxbox-set! b-got 1)
                     (fiber-mutex-unlock! m))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand r 1) 0) (fiber-yield))
                     (fiber-mutex-unlock! m))
                   nu)))
               (if (and (fx= (atomic-fxbox-ref violated) 0)
                        (fx= (atomic-fxbox-ref b-got) 1)
                        (fiber-mutex-try-lock! m))
                   (begin
                     (fiber-mutex-unlock! m)
                     (set! mtx-race-ok (fx+ mtx-race-ok 1))))
               (rlp (fx+ r 1)))))
       (test-equal 60 mtx-race-ok))

     ;; 17. Direct zero-channel timed fiber-latch-wait-timeout!: validation, already-zero,
     ;;     sequential stale-waiter cleanup, timely wake, and 6-waiter mixed broadcast
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-latch-wait-timeout! 'bad 0.1) #f)))
     (let ((l0 (make-fiber-latch 0)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-latch-wait-timeout! l0 -1) #f)))
       (test-equal #t (fiber-latch-wait-timeout! l0 0 'to)))
     (let ((lt (make-fiber-latch 2)))
       (test-equal 'to0 (fiber-latch-wait-timeout! lt 0 'to0))
       (test-equal 'to1 (fiber-latch-wait-timeout! lt 0.002 'to1))
       (test-equal 'to2 (fiber-latch-wait-timeout! lt 0.002 'to2))
       (let ((woken (make-atomic-fxbox 0))
             (ready (make-atomic-fxbox 0)))
         (with-nursery
          (lambda (nu)
            (let lp ((i 0))
              (if (fx< i 6)
                  (begin
                    (fiber-spawn
                     (lambda ()
                       (atomic-fxbox+/fetch! ready 1)
                       (if (fx= (fxand i 1) 0)
                           (if (eq? (fiber-latch-wait-timeout! lt 2.0 'to-never) #t)
                               (atomic-fxbox+/fetch! woken 1))
                           (begin
                             (fiber-latch-wait! lt)
                             (atomic-fxbox+/fetch! woken 1))))
                     nu)
                    (lp (fx+ i 1)))))
            (let spin ()
              (if (fx< (atomic-fxbox-ref ready) 6)
                  (begin (fiber-yield) (spin))))
            (fiber-yield)
            (fiber-latch-count-down! lt 1)
            (fiber-latch-count-down! lt 1)))
         (test-equal 6 (atomic-fxbox-ref woken))))

     ;; 18. Timed writer-fair wait-bit RWLock: read-lock-timeout! & write-lock-timeout!
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-lock-timeout! 'bad 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-lock-timeout! 'bad 0.1) #f)))
     (let ((rw (make-fiber-rwlock)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-lock-timeout! rw -1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-lock-timeout! rw -1) #f)))
       ;; Fast paths & 0-timeout
       (test-equal #t (fiber-rwlock-write-lock-timeout! rw 0 'to))
       (test-equal 'to-r (fiber-rwlock-read-lock-timeout! rw 0 'to-r))
       (test-equal 'to-w (fiber-rwlock-write-lock-timeout! rw 0 'to-w))
       (fiber-rwlock-write-unlock! rw)
       (test-equal #t (fiber-rwlock-read-lock-timeout! rw 0 'to))
       (test-equal 'to-w (fiber-rwlock-write-lock-timeout! rw 0 'to-w))
       ;; Writer-timeout reader-cascade: R1 holds read lock, timed W1 queues,
       ;; R2 queues behind W1 -> W1 times out -> R2 MUST wake IMMEDIATELY while R1 STILL holds read lock!
       (let ((w1-res 'unset)
             (r2-entered (make-fiber-oneshot))
             (r1-release (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (set! w1-res (fiber-rwlock-write-lock-timeout! rw 0.005 'to-w1)))
             nu)
            (fiber-spawn
             (lambda ()
               ;; Deterministically wait until W1 has parked (writer-fairness makes try-read fail)
               (let wait-w1 ()
                 (if (fiber-rwlock-try-read-lock! rw)
                     (begin
                       (fiber-rwlock-read-unlock! rw)
                       (fiber-yield)
                       (wait-w1))))
               (fiber-rwlock-read-lock! rw)
               (fiber-oneshot-send! r2-entered #t)
               (fiber-oneshot-recv! r1-release)
               (fiber-rwlock-read-unlock! rw))
             nu)
            ;; Wait for R2 to acquire read lock BEFORE R1 unlocks!
            (test-equal #t (fiber-oneshot-recv-timeout! r2-entered 2.0 'deadlock))
            (fiber-oneshot-send! r1-release #t)
            (fiber-rwlock-read-unlock! rw)))
         (test-equal 'to-w1 w1-res))
       ;; Timely write & read handoffs
       (fiber-rwlock-write-lock! rw)
       (let ((r-got 'unset)
             (ready (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! ready #t)
               (set! r-got (fiber-rwlock-read-lock-timeout! rw 2.0 'to))
               (if (eq? r-got #t) (fiber-rwlock-read-unlock! rw)))
             nu)
            (fiber-oneshot-recv! ready)
            (fiber-yield)
            (fiber-rwlock-write-unlock! rw)))
         (test-equal #t r-got))
       (test-equal #t (fiber-rwlock-try-write-lock! rw))
       (fiber-rwlock-write-unlock! rw))

     ;; 60-round tight RWLock race: timed writers + readers + unlock verifying RW mutual exclusion
     (let ((rw-race-ok 0))
       (let rlp ((r 0))
         (if (fx< r 60)
             (let ((rw (make-fiber-rwlock))
                   (r-act (make-atomic-fxbox 0))
                   (w-act (make-atomic-fxbox 0))
                   (bad (make-atomic-fxbox 0)))
               (fiber-rwlock-read-lock! rw)
               (atomic-fxbox+/fetch! r-act 1)
               (with-nursery
                (lambda (nu)
                  (fiber-spawn
                   (lambda ()
                     (if (eq? (fiber-rwlock-write-lock-timeout! rw 0.0004 'to) #t)
                         (begin
                           (atomic-fxbox+/fetch! w-act 1)
                           (if (or (fx> (atomic-fxbox-ref r-act) 0)
                                   (fx> (atomic-fxbox-ref w-act) 1))
                               (atomic-fxbox+/fetch! bad 1))
                           (atomic-fxbox-/fetch! w-act 1)
                           (fiber-rwlock-write-unlock! rw))))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (if (eq? (fiber-rwlock-read-lock-timeout! rw 1.0 'to) #t)
                         (begin
                           (atomic-fxbox+/fetch! r-act 1)
                           (if (fx> (atomic-fxbox-ref w-act) 0)
                               (atomic-fxbox+/fetch! bad 1))
                           (atomic-fxbox-/fetch! r-act 1)
                           (fiber-rwlock-read-unlock! rw))
                         (atomic-fxbox+/fetch! bad 1)))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand r 1) 0) (fiber-yield))
                     (atomic-fxbox-/fetch! r-act 1)
                     (fiber-rwlock-read-unlock! rw))
                   nu)))
               (if (and (fx= (atomic-fxbox-ref bad) 0)
                        (fiber-rwlock-try-write-lock! rw))
                   (begin
                     (fiber-rwlock-write-unlock! rw)
                     (set! rw-race-ok (fx+ rw-race-ok 1))))
               (rlp (fx+ r 1)))))
       (test-equal 60 rw-race-ok))

     ;; 19. Timed poison-free fiber-once-call-timeout!: validation, fast path,
     ;;     zero/short timeout during running init, timely wake on commit,
     ;;     poison-free rollback + takeover, and 60-round tight SMP race
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-call-timeout! 'bad (lambda () 1) 0.1) #f)))
     (let ((o0 (make-fiber-once)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-call-timeout! o0 'not-proc 0.1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-call-timeout! o0 (lambda () 1) -1) #f)))
       ;; Uninit runs thunk directly even with 0 timeout; committed returns wait-free
       (test-equal 777 (fiber-once-call-timeout! o0 (lambda () 777) 0 'to))
       (test-equal 777 (fiber-once-call-timeout! o0 (lambda () (error "must not run")) 0 'to))
       (test-equal #t (fiber-once-done? o0)))

     ;; Timeout while initializer is running leaves once unpoisoned; later commit wakes remaining waiters
     (let ((o1 (make-fiber-once))
           (gate (make-fiber-oneshot))
           (in-init (make-fiber-oneshot))
           (init-res 'unset)
           (to-res 'unset)
           (late-res 'unset))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (set! init-res
                   (fiber-once-call!
                    o1
                    (lambda ()
                      (fiber-oneshot-send! in-init #t)
                      (fiber-oneshot-recv! gate)
                      'committed-ok))))
           nu)
          (fiber-oneshot-recv! in-init)
          ;; Zero-timeout & short-timeout while running return timeout-val
          (test-equal 'to0 (fiber-once-call-timeout! o1 (lambda () 'never) 0 'to0))
          (set! to-res (fiber-once-call-timeout! o1 (lambda () 'never) 0.005 'to-short))
          ;; Spawn a second timed waiter that waits generously until commit
          (let ((w-ready (make-fiber-oneshot)))
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! w-ready #t)
               (set! late-res (fiber-once-call-timeout! o1 (lambda () 'never) 2.0 'to-never)))
             nu)
            (fiber-oneshot-recv! w-ready)
            (fiber-yield)
            (fiber-oneshot-send! gate #t))))
       (test-equal 'to-short to-res)
       (test-equal 'committed-ok init-res)
       (test-equal 'committed-ok late-res))

     ;; Poison-free rollback wakes timed waiter to take over and succeed (even returning #f!)
     (let ((o2 (make-fiber-once))
           (in-init (make-fiber-oneshot))
           (fail-gate (make-fiber-oneshot))
           (w-ready (make-fiber-oneshot))
           (err-caught #f)
           (takeover-res 'unset))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (set! err-caught
                   (with-exception-catcher
                    (lambda (e) e)
                    (lambda ()
                      (fiber-once-call!
                       o2
                       (lambda ()
                         (fiber-oneshot-send! in-init #t)
                         (fiber-oneshot-recv! fail-gate)
                         (raise 'init-failed)))))))
           nu)
          (fiber-oneshot-recv! in-init)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! w-ready #t)
             (set! takeover-res (fiber-once-call-timeout! o2 (lambda () #f) 2.0 'to-never)))
           nu)
          (fiber-oneshot-recv! w-ready)
          (fiber-yield)
          (fiber-oneshot-send! fail-gate #t)))
       (test-equal 'init-failed err-caught)
       (test-equal #f takeover-res)
       (test-equal #t (fiber-once-done? o2))
       (test-equal #f (fiber-once-try-get o2 'missing)))

     ;; 60-round tight SMP race: slow/failing initializer + timed waiters + untimed waiter
     (let ((once-race-ok 0))
       (let rlp ((r 0))
         (if (fx< r 60)
             (let ((o (make-fiber-once))
                   (inits (make-atomic-fxbox 0))
                   (bad (make-atomic-fxbox 0))
                   (untimed-val 'unset))
               (with-nursery
                (lambda (nu)
                  ;; Initializer: even rounds succeed, odd rounds fail once
                  (fiber-spawn
                   (lambda ()
                     (with-exception-catcher
                      (lambda (_) #f)
                      (lambda ()
                        (fiber-once-call!
                         o
                         (lambda ()
                           (fiber-yield)
                           (if (fx= (fxand r 1) 1)
                               (raise 'odd-fail)
                               (begin
                                 (atomic-fxbox+/fetch! inits 1)
                                 (fx+ 1000 r))))))))
                   nu)
                  ;; 2 short timed waiters that may time out or win takeover on odd rounds
                  (let tlp ((j 0))
                    (if (fx< j 2)
                        (begin
                          (fiber-spawn
                           (lambda ()
                             (let ((v (fiber-once-call-timeout!
                                       o
                                       (lambda ()
                                         (atomic-fxbox+/fetch! inits 1)
                                         (fx+ 1000 r))
                                       0.0005
                                       'to)))
                               (if (not (or (eq? v 'to) (eqv? v (fx+ 1000 r))))
                                   (atomic-fxbox+/fetch! bad 1))))
                           nu)
                          (tlp (fx+ j 1)))))
                  ;; 1 untimed waiter guaranteed to observe or commit (1000 + r)
                  (fiber-spawn
                   (lambda ()
                     (set! untimed-val
                           (fiber-once-call!
                            o
                            (lambda ()
                              (atomic-fxbox+/fetch! inits 1)
                              (fx+ 1000 r)))))
                   nu)))
               (if (and (fx= (atomic-fxbox-ref bad) 0)
                        (fx= (atomic-fxbox-ref inits) 1)
                        (eqv? untimed-val (fx+ 1000 r))
                        (fiber-once-done? o))
                   (set! once-race-ok (fx+ once-race-ok 1)))
               (rlp (fx+ r 1)))))
       (test-equal 60 once-race-ok))

     ;; 20. Generation-safe timed reusable barrier (`fiber-barrier-wait-timeout!`),
     ;;     `fiber-barrier-parties`, `fiber-barrier-generation`, and wait-free capacity queries
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-barrier-parties 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-barrier-generation 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-barrier-wait-timeout! 'bad 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-channel-capacity 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-capacity 'bad) #f)))
     (test-equal 0 (fiber-channel-capacity (make-fiber-channel 0)))
     (test-equal 16 (fiber-channel-capacity (make-fiber-channel 16)))
     (test-equal 8 (fiber-channel-capacity (make-fiber-spsc-channel 8)))
     (test-equal 7 (fiber-broadcast-capacity (make-fiber-broadcast 7)))

     ;; Single-party barrier completes immediately even at 0 timeout
     (let ((b1 (make-fiber-barrier 1)))
       (test-equal 1 (fiber-barrier-parties b1))
       (test-equal 0 (fiber-barrier-generation b1))
       (test-equal #t (fiber-barrier-wait-timeout! b1 0 'to))
       (test-equal 1 (fiber-barrier-generation b1))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-barrier-wait-timeout! b1 -1) #f))))

     ;; 3-party barrier: 0-timeout returns default 'timeout (unambiguous with #f follower),
     ;; 2 concurrent timed waiters time out cleanly & refund slots, then 3 live fibers complete gen 0->1
     (let ((b3 (make-fiber-barrier 3)))
       (test-equal 3 (fiber-barrier-parties b3))
       (test-equal 0 (fiber-barrier-generation b3))
       (test-equal 'timeout (fiber-barrier-wait-timeout! b3 0))
       (let ((r1 'unset) (r2 'unset))
         (with-nursery
          (lambda (nu)
            (fiber-spawn (lambda () (set! r1 (fiber-barrier-wait-timeout! b3 0.004 'to1))) nu)
            (fiber-spawn (lambda () (set! r2 (fiber-barrier-wait-timeout! b3 0.004 'to2))) nu)))
         (test-equal 'to1 r1)
         (test-equal 'to2 r2)
         ;; Generation MUST NOT have advanced!
         (test-equal 0 (fiber-barrier-generation b3)))
       ;; Now 2 timed + 1 untimed fiber complete gen 0 -> 1 cleanly (1 leader #t, 2 followers #f)
       (let ((leaders (make-atomic-fxbox 0))
             (followers (make-atomic-fxbox 0)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (let ((r (fiber-barrier-wait-timeout! b3 2.0 'to)))
                 (if (eq? r #t) (atomic-fxbox+/fetch! leaders 1))
                 (if (eq? r #f) (atomic-fxbox+/fetch! followers 1))))
             nu)
            (fiber-spawn
             (lambda ()
               (let ((r (fiber-barrier-wait-timeout! b3 2.0 'to)))
                 (if (eq? r #t) (atomic-fxbox+/fetch! leaders 1))
                 (if (eq? r #f) (atomic-fxbox+/fetch! followers 1))))
             nu)
            (fiber-spawn
             (lambda ()
               (let ((r (fiber-barrier-wait! b3)))
                 (if (eq? r #t) (atomic-fxbox+/fetch! leaders 1))
                 (if (eq? r #f) (atomic-fxbox+/fetch! followers 1))))
             nu)))
         (test-equal 1 (atomic-fxbox-ref leaders))
         (test-equal 2 (atomic-fxbox-ref followers))
         (test-equal 1 (fiber-barrier-generation b3))))

     ;; 60-round tight SMP barrier-timeout race (3-party barrier, 2 timed + 2 live arrivers):
     ;; Verifies exact participant conservation across every round (generation advances iff 3 live arrived!)
     (let ((bar-race-ok 0))
       (let rlp ((r 0))
         (if (fx< r 60)
             (let ((b (make-fiber-barrier 3))
                   (leaders (make-atomic-fxbox 0))
                   (followers (make-atomic-fxbox 0))
                   (timeouts (make-atomic-fxbox 0))
                   (bad (make-atomic-fxbox 0)))
               (with-nursery
                (lambda (nu)
                  ;; 2 short timed waiters
                  (let tlp ((j 0))
                    (if (fx< j 2)
                        (begin
                          (fiber-spawn
                           (lambda ()
                             (let ((res (fiber-barrier-wait-timeout! b 0.0004 'to)))
                               (cond
                                 ((eq? res #t) (atomic-fxbox+/fetch! leaders 1))
                                 ((eq? res #f) (atomic-fxbox+/fetch! followers 1))
                                 ((eq? res 'to) (atomic-fxbox+/fetch! timeouts 1))
                                 (else (atomic-fxbox+/fetch! bad 1)))))
                           nu)
                          (tlp (fx+ j 1)))))
                  ;; 1 generous timed waiter
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand r 1) 0) (fiber-yield))
                     (let ((res (fiber-barrier-wait-timeout! b 0.005 'to)))
                       (cond
                         ((eq? res #t) (atomic-fxbox+/fetch! leaders 1))
                         ((eq? res #f) (atomic-fxbox+/fetch! followers 1))
                         ((eq? res 'to) (atomic-fxbox+/fetch! timeouts 1))
                         (else (atomic-fxbox+/fetch! bad 1)))))
                   nu)))
               (let ((g (fiber-barrier-generation b))
                     (ld (atomic-fxbox-ref leaders))
                     (fl (atomic-fxbox-ref followers))
                     (to (atomic-fxbox-ref timeouts)))
                 (if (and (fx= (atomic-fxbox-ref bad) 0)
                          (fx= (fx+ ld (fx+ fl to)) 3)
                          (or (and (fx= g 1) (fx= ld 1) (fx= fl 2) (fx= to 0))
                              (and (fx= g 0) (fx= ld 0) (fx= fl 0) (fx= to 3))))
                     (begin
                       ;; Barrier MUST remain completely reusable for a clean subsequent generation!
                       (let ((ld2 (make-atomic-fxbox 0)))
                         (with-nursery
                          (lambda (nu)
                            (let lp ((k 0))
                              (if (fx< k 3)
                                  (begin
                                    (fiber-spawn
                                     (lambda ()
                                       (if (fiber-barrier-wait! b)
                                           (atomic-fxbox+/fetch! ld2 1)))
                                     nu)
                                    (lp (fx+ k 1)))))))
                         (if (and (fx= (atomic-fxbox-ref ld2) 1)
                                  (fx= (fiber-barrier-generation b) (fx+ g 1)))
                             (set! bar-race-ok (fx+ bar-race-ok 1)))))))
               (rlp (fx+ r 1)))))
       (test-equal 60 bar-race-ok)))
   workers: w))

;;;============================================================================

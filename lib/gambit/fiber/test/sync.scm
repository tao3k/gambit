;;;============================================================================

;;; File: "sync.scm"

;;; (gambit fiber) — Async/Await, Semaphore, Promise, Timeout & Combinator Tests

;;;============================================================================

;; Structured fiber-async / fiber-await + fiber-task-channel + fiber-select
;; composition, multi-await broadcast, exception propagation, and lock-free
;; counting fiber-semaphore bounded concurrency stress across P cores.
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-async 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-await 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-task-done? 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-task-channel 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-semaphore -1) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-acquire! 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-semaphore-release! (make-fiber-semaphore 1) -1) #f)))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (multi-sum (make-atomic-fxbox 0))
       (race-winner #f)
       (err-caught #f)
       (nursery-err #f)
       (max-active (make-atomic-fxbox 0))
       (cur-active (make-atomic-fxbox 0))
       (sem-done (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     ;; 1. Multi-awaiter broadcast on a single fiber-async task + idempotent fast await
     (with-nursery
      (lambda (n)
        (let ((t (fiber-async (lambda () (fiber-sleep! 0.01) 777) n)))
          (test-equal #t (fiber-task? t))
          (let lp ((i 0))
            (if (fx< i 6)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (atomic-fxbox+/fetch! multi-sum (fiber-await t)))
                   n)
                  (lp (fx+ i 1)))))
          (test-equal 777 (fiber-await t))
          (test-equal #t (fiber-task-done? t)))))
     ;; 2. Racing two fiber-async tasks via fiber-task-channel + fiber-select
     (with-nursery
      (lambda (n)
        (let ((t-slow (fiber-async (lambda () (fiber-sleep! 0.05) 'slow) n))
              (t-fast (fiber-async (lambda () (fiber-sleep! 0.005) 'fast) n)))
          (set! race-winner
            (fiber-select
              (recv: (fiber-task-channel t-slow) (_) (fiber-await t-slow))
              (recv: (fiber-task-channel t-fast) (_) (fiber-await t-fast))
              (timeout: 2.0 'timed-out))))))
     ;; 3. Detached fiber-async isolates exception and re-raises on fiber-await
     (let ((t-err (fiber-async (lambda () (fiber-yield) (raise 'async-boom)))))
       (set! err-caught
         (with-exception-catcher (lambda (e) e) (lambda () (fiber-await t-err)))))
     ;; 4. Nursery-attached fiber-async propagates exception to both await & nursery
     (set! nursery-err
       (with-exception-catcher
        (lambda (e) e)
        (lambda ()
          (with-nursery
           (lambda (n)
             (let ((t (fiber-async (lambda () (fiber-yield) (raise 'nursery-async-boom)) n)))
               (with-exception-catcher (lambda (_) #f) (lambda () (fiber-await t)))))))))
     ;; 5. Counting fiber-semaphore: 4 permits, 40 fibers x 20 critical sections = 800 ops
     (let ((sem (make-fiber-semaphore 4)))
       (test-equal #t (fiber-semaphore? sem))
       (test-equal #t (fiber-semaphore-try-acquire! sem))
       (fiber-semaphore-release! sem)
       (with-nursery
        (lambda (n)
          (let lp ((i 0))
            (if (fx< i 40)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let inner ((k 0))
                       (if (fx< k 20)
                           (begin
                             (with-fiber-semaphore
                              sem
                              (lambda ()
                                (let ((now (fx+ (atomic-fxbox+/fetch! cur-active 1) 1)))
                                  (let mx ()
                                    (let ((m (atomic-fxbox-ref max-active)))
                                      (if (fx> now m)
                                          (if (not (fx= (atomic-fxbox-compare-and-swap! max-active m now) m))
                                              (mx)))))
                                  (if (fx= (fxand k 3) 0) (fiber-yield))
                                  (atomic-fxbox+/fetch! cur-active -1)
                                  (atomic-fxbox+/fetch! sem-done 1))))
                             (inner (fx+ k 1))))))
                   n)
                  (lp (fx+ i 1)))))))))
   workers: w)
  (test-equal (fx* 6 777) (atomic-fxbox-ref multi-sum))
  (test-equal 'fast race-winner)
  (test-equal 'async-boom err-caught)
  (test-equal 'nursery-async-boom nursery-err)
  (test-equal 800 (atomic-fxbox-ref sem-done))
  (test-equal 0 (atomic-fxbox-ref cur-active))
  (test-equal #t (fx<= (atomic-fxbox-ref max-active) 4)))

;; Structured timeout scope (with-nursery-timeout): validation, early completion
;; without cancelling (10s timeout exits in < 0.5s), multi-value return,
;; expiry cancelling spawned children waiting on nursery-cancel-channel even
;; after body returns, zero-second immediate cancel, and exception unwind.
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-nursery-timeout -1 (lambda (n) n)) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-nursery-timeout 'bad (lambda (n) n)) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-nursery-timeout 1 'bad) #f)))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (n-waiters (max 4 (min 8 p)))
       (early-res #f)
       (early-cancelled? 'unset)
       (timeout-woken (make-atomic-fxbox 0))
       (zero-cancelled? #f)
       (unwind-err #f)
       (t0 (real-time)))
  (run-fibers
   (lambda ()
     ;; 1. Early completion with multi-value return + 10s timer disarmed immediately
     (set! early-res
       (call-with-values
        (lambda ()
          (with-nursery-timeout
           10.0
           (lambda (n)
             (fiber-spawn (lambda () (fiber-yield)) n)
             (set! early-cancelled? (nursery-cancelled? n))
             (values 'ok 42))))
        list))
     ;; 2. Expiry cancels nursery & wakes children parked on nursery-cancel-channel
     ;;    even when proc spawns children and returns immediately!
     (with-nursery-timeout
      0.02
      (lambda (n)
        (let ((work (make-fiber-channel 1))
              (done (nursery-cancel-channel n)))
          (let lp ((i 0))
            (if (fx< i n-waiters)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (fiber-select
                       (recv: work (v) v)
                       (recv: done (_eof)
                         (atomic-fxbox+/fetch! timeout-woken 1))))
                   n)
                  (lp (fx+ i 1))))))))
     ;; 3. Zero-second timeout immediately marks nursery cancelled
     (with-nursery-timeout
      0
      (lambda (n)
        (set! zero-cancelled? (nursery-cancelled? n))))
     ;; 4. Exception unwind propagates error and disarms 10s timer immediately
     (set! unwind-err
       (with-exception-catcher
        (lambda (e) e)
        (lambda ()
          (with-nursery-timeout
           10.0
           (lambda (n)
             (fiber-spawn (lambda () (fiber-yield)) n)
             (raise 'timeout-scope-boom)))))))
   workers: w)
  (test-equal '(ok 42) early-res)
  (test-equal #f early-cancelled?)
  (test-equal n-waiters (atomic-fxbox-ref timeout-woken))
  (test-equal #t zero-cancelled?)
  (test-equal 'timeout-scope-boom unwind-err)
  (test-equal #t (< (- (real-time) t0) 0.5)))

;; Structured parallel combinators: fiber-join-all & fiber-race
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-all 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-all (list 'not-proc)) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-race '()) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-race 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-race (list 'not-proc)) #f)))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (empty-join #f)
       (ordered-join #f)
       (join-err #f)
       (race-win #f)
       (race-hedged #f)
       (race-all-err #f))
  (run-fibers
   (lambda ()
     ;; 1. fiber-join-all empty + 16 concurrent ordered results
     (set! empty-join (fiber-join-all '()))
     (set! ordered-join
       (fiber-join-all
        (let build ((i 0) (acc '()))
          (if (fx= i 16)
              (reverse acc)
              (let ((idx i))
                (build (fx+ i 1)
                       (cons (lambda ()
                               (if (fx= (fxand idx 1) 0) (fiber-yield))
                               (fx* idx idx))
                             acc)))))))
     ;; 2. fiber-join-all propagates first exception
     (set! join-err
       (with-exception-catcher
        (lambda (e) e)
        (lambda ()
          (fiber-join-all
           (list (lambda () (fiber-yield) 1)
                 (lambda () (raise 'join-boom))
                 (lambda () (fiber-sleep! 0.01) 3))))))
     ;; 3. fiber-race picks fastest winner
     (set! race-win
       (fiber-race
        (list (lambda () (fiber-sleep! 0.04) 'slow)
              (lambda () (fiber-sleep! 0.005) 'fast)
              (lambda () (fiber-sleep! 0.06) 'slower))))
     ;; 4. fiber-race hedged: a failing branch does not abort a succeeding sibling
     (set! race-hedged
       (fiber-race
        (list (lambda () (raise 'flaky-mirror))
              (lambda () (fiber-sleep! 0.01) 'healthy-mirror))))
     ;; 5. fiber-race raises error when all branches fail
     (set! race-all-err
       (with-exception-catcher
        (lambda (e) e)
        (lambda ()
          (fiber-race
           (list (lambda () (raise 'err-all))
                 (lambda () (fiber-yield) (raise 'err-all))))))))
   workers: w)
  (test-equal '() empty-join)
  (test-equal '(0 1 4 9 16 25 36 49 64 81 100 121 144 169 196 225) ordered-join)
  (test-equal 'join-boom join-err)
  (test-equal 'fast race-win)
  (test-equal 'healthy-mirror race-hedged)
  (test-equal 'err-all race-all-err))

;; Lock-free one-shot fiber-promise: validation, unique CAS deliver/fail winner
;; across 8 competing producers, 8 concurrent broadcast awaiters, exception fail
;; propagation, and fiber-select composition via fiber-promise-channel.
(let ((pr (make-fiber-promise)))
  (test-equal #t (fiber-promise? pr))
  (test-equal #f (fiber-promise? 'not-prom))
  (test-equal #f (fiber-promise-fulfilled? pr))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-promise-fulfilled? 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-promise-channel 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-promise-deliver! 'bad 1) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-promise-fail! 'bad 'e) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-promise-await 'bad) #f)))
  (test-equal #t (fiber-promise-deliver! pr 'first))
  (test-equal #f (fiber-promise-deliver! pr 'second))
  (test-equal #f (fiber-promise-fail! pr 'late-err))
  (test-equal #t (fiber-promise-fulfilled? pr))
  (test-equal 'first (fiber-promise-await pr)))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (deliver-wins (make-atomic-fxbox 0))
       (await-vals (make-vector 8 #f))
       (fail-caught #f)
       (sel-prom-res #f))
  (run-fibers
   (lambda ()
     ;; 1. 8 competing producers race to deliver; strictly 1 wins, all 8 awaiters see same value
     (let ((pr (make-fiber-promise)))
       (with-nursery
        (lambda (n)
          (let lp ((i 0))
            (if (fx< i 8)
                (let ((idx i))
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand idx 1) 0) (fiber-yield))
                     (if (fiber-promise-deliver! pr (fx+ 100 idx))
                         (atomic-fxbox+/fetch! deliver-wins 1)))
                   n)
                  (fiber-spawn
                   (lambda ()
                     (vector-set! await-vals idx (fiber-promise-await pr)))
                   n)
                  (lp (fx+ i 1)))))))
       (let ((expected (vector-ref await-vals 0)))
         (test-equal #t (and (fx>= expected 100) (fx< expected 108)))
         (let chk ((i 1))
           (if (fx< i 8)
               (begin
                 (test-equal expected (vector-ref await-vals i))
                 (chk (fx+ i 1)))))))
     ;; 2. fiber-promise-fail! broadcasts exception to awaiters
     (let ((pf (make-fiber-promise)))
       (with-nursery
        (lambda (n)
          (fiber-spawn (lambda () (fiber-yield) (fiber-promise-fail! pf 'prom-boom)) n)
          (set! fail-caught
            (with-exception-catcher (lambda (e) e) (lambda () (fiber-promise-await pf)))))))
     ;; 3. fiber-promise-channel composes natively with fiber-select + timeout:
     (let ((ps (make-fiber-promise)))
       (with-nursery
        (lambda (n)
          (fiber-spawn (lambda () (fiber-sleep! 0.008) (fiber-promise-deliver! ps 'sel-ok)) n)
          (set! sel-prom-res
            (fiber-select
              (recv: (fiber-promise-channel ps) (_) (fiber-promise-await ps))
              (timeout: 2.0 'timed-out)))))))
   workers: w)
  (test-equal 1 (atomic-fxbox-ref deliver-wins))
  (test-equal 'prom-boom fail-caught)
  (test-equal 'sel-ok sel-prom-res))

;; Bounded-concurrency structured fiber-map & fiber-for-each: validation,
;; exact order preservation, strict concurrency cap (max-active <= limit),
;; and exception propagation.
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-map 'bad '(1 2)) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-map values 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-map values '(1 2) 0) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-for-each 'bad '(1 2)) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-for-each void '(1 2) -1) #f)))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (cur-a (make-atomic-fxbox 0))
       (max-a (make-atomic-fxbox 0))
       (fe-cur (make-atomic-fxbox 0))
       (fe-max (make-atomic-fxbox 0))
       (fe-sum (make-atomic-fxbox 0))
       (empty-res #f)
       (mapped #f)
       (map-err #f)
       (input (let mk ((i 0) (acc '()))
                (if (fx= i 32) (reverse acc) (mk (fx+ i 1) (cons i acc))))))
  (run-fibers
   (lambda ()
     (set! empty-res (fiber-map (lambda (x) x) '() 4))
     (set! mapped
       (fiber-map
        (lambda (x)
          (let ((now (fx+ (atomic-fxbox+/fetch! cur-a 1) 1)))
            (let mx ()
              (let ((m (atomic-fxbox-ref max-a)))
                (if (fx> now m)
                    (if (not (fx= (atomic-fxbox-compare-and-swap! max-a m now) m))
                        (mx)))))
            (if (fx= (fxand x 3) 0) (fiber-yield))
            (atomic-fxbox+/fetch! cur-a -1)
            (fx+ (fx* x 2) 1)))
        input
        4))
     (fiber-for-each
      (lambda (x)
        (let ((now (fx+ (atomic-fxbox+/fetch! fe-cur 1) 1)))
          (let mx ()
            (let ((m (atomic-fxbox-ref fe-max)))
              (if (fx> now m)
                  (if (not (fx= (atomic-fxbox-compare-and-swap! fe-max m now) m))
                      (mx)))))
          (if (fx= (fxand x 3) 0) (fiber-yield))
          (atomic-fxbox+/fetch! fe-sum x)
          (atomic-fxbox+/fetch! fe-cur -1)))
      input
      3)
     (set! map-err
       (with-exception-catcher
        (lambda (e) e)
        (lambda ()
          (fiber-map (lambda (x) (if (fx= x 5) (raise 'map-boom) x)) input 4)))))
   workers: w)
  (test-equal '() empty-res)
  (test-equal (map (lambda (x) (fx+ (fx* x 2) 1)) input) mapped)
  (test-equal #t (fx<= (atomic-fxbox-ref max-a) 4))
  (test-equal 0 (atomic-fxbox-ref cur-a))
  (test-equal #t (fx<= (atomic-fxbox-ref fe-max) 3))
  (test-equal 0 (atomic-fxbox-ref fe-cur))
  (test-equal 496 (atomic-fxbox-ref fe-sum))
  (test-equal 'map-boom map-err))

;;;----------------------------------------------------------------------------
;;; Structured Bounded Fiber Worker Pool (fiber-pool)

(test-equal #f (fiber-pool? 'nope))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-pool 0) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-pool 2 0) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-pool 2 4) #f))) ;; outside run-fibers
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-submit! 'bad (lambda () 1)) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-close! 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-pool 2 'bad) #f)))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p))))
  (run-fibers
   (lambda ()
     ;; 1. Bounded concurrency cap, exception isolation (worker survives), fiber-select composition
     (let ((cur-active (make-atomic-fxbox 0))
           (max-active (make-atomic-fxbox 0))
           (sum (make-atomic-fxbox 0))
           (err-got #f)
           (sel-got #f)
           (closed-err? #f))
       (let ((pool (make-fiber-pool 3 4)))
         (test-equal #t (fiber-pool? pool))
         (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-submit! pool 'not-proc) #f)))
         (let ((bad-task (fiber-pool-submit! pool (lambda () (raise 'job-failed)))))
           (test-equal #t (fiber-task? bad-task))
           (set! err-got (with-exception-catcher (lambda (e) e) (lambda () (fiber-await bad-task)))))
         (let ((sel-task (fiber-pool-submit! pool (lambda () (fiber-sleep! 0.005) 'via-select))))
           (set! sel-got (fiber-select
                           (recv: (fiber-task-channel sel-task) (_) (fiber-await sel-task)))))
         ;; Submit 60 jobs across 3 workers (proves faulting worker survived & cap <= 3)
         (let ((tasks
                (let lp ((i 0) (acc '()))
                  (if (fx< i 60)
                      (lp (fx+ i 1)
                          (cons (fiber-pool-submit!
                                 pool
                                 (lambda ()
                                   (let ((now (fx+ (atomic-fxbox+/fetch! cur-active 1) 1)))
                                     (let upd ()
                                       (let ((m (atomic-fxbox-ref max-active)))
                                         (if (and (fx> now m)
                                                  (not (fx= (atomic-fxbox-compare-and-swap! max-active m now) m)))
                                             (upd)))))
                                   (fiber-yield)
                                   (atomic-fxbox+/fetch! cur-active -1)
                                   (atomic-fxbox+/fetch! sum i)
                                   (fx* i 2)))
                                acc))
                      (reverse acc)))))
           (let chk ((ts tasks) (i 0))
             (if (pair? ts)
                 (begin
                   (test-equal (fx* i 2) (fiber-await (car ts)))
                   (chk (cdr ts) (fx+ i 1))))))
         ;; Close drains & is idempotent; post-close submit raises
         (fiber-pool-close! pool)
         (fiber-pool-close! pool)
         (set! closed-err?
               (with-exception-catcher
                (lambda (e) #t)
                (lambda () (fiber-pool-submit! pool (lambda () 1)) #f))))
       (test-equal 'job-failed err-got)
       (test-equal 'via-select sel-got)
       (test-equal #t (fx<= (atomic-fxbox-ref max-active) 3))
       (test-equal 0 (atomic-fxbox-ref cur-active))
       (test-equal 1770 (atomic-fxbox-ref sum))
       (test-equal #t closed-err?))

     ;; 2. with-fiber-pool drains all jobs even when scope raises an exception
     (let ((drained (make-atomic-fxbox 0))
           (scope-err #f))
       (set! scope-err
             (with-exception-catcher
              (lambda (e) e)
              (lambda ()
                (with-fiber-pool
                 4
                 (lambda (pool)
                   (let lp ((i 0))
                     (if (fx< i 24)
                         (begin
                           (fiber-pool-submit!
                            pool
                            (lambda ()
                              (fiber-yield)
                              (atomic-fxbox+/fetch! drained 1)))
                           (lp (fx+ i 1)))))
                   (raise 'scope-abort))
                 8))))
       (test-equal 'scope-abort scope-err)
       (test-equal 24 (atomic-fxbox-ref drained)))

     ;; 3. Multi-core SMP pool stress (8 submitter fibers x 50 jobs = 400 jobs)
     (let ((total-sum (make-atomic-fxbox 0)))
       (with-fiber-pool
        6
        (lambda (pool)
          (with-nursery
           (lambda (nu)
             (let slp ((s 0))
               (if (fx< s 8)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (let jlp ((j 0))
                          (if (fx< j 50)
                              (let ((t (fiber-pool-submit! pool (lambda () (fx+ (fx* s 100) j)))))
                                (atomic-fxbox+/fetch! total-sum (fiber-await t))
                                (jlp (fx+ j 1))))))
                      nu)
                     (slp (fx+ s 1))))))))
        16)
       ;; sum_{s=0..7, j=0..49} (100s + j) = 8*(49*50/2) + 50*100*(7*8/2) = 9800 + 140000 = 149800
       (test-equal 149800 (atomic-fxbox-ref total-sum)))

     ;; 4. Lazy done-ch, single-waiter/multi-waiter broadcast, fiber-try-await & fiber-await-timeout
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-try-await 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-await-timeout 'bad 0.1) #f)))
     (let* ((gate (make-fiber-oneshot))
            (t-ok (fiber-async (lambda () (fiber-oneshot-recv! gate) #f))))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-await-timeout t-ok -1) #f)))
       ;; Pending non-blocking poll & zero/short timeout
       (test-equal 'still-running (fiber-try-await t-ok 'still-running))
       (test-equal #f (fiber-try-await t-ok))
       (test-equal 'timed-out (fiber-await-timeout t-ok 0 'timed-out))
       (test-equal 'timed-out (fiber-await-timeout t-ok 0.002 'timed-out))
       ;; Unblock task and verify timely completion returns #f payload accurately
       (fiber-oneshot-send! gate 'go)
       (test-equal #f (fiber-await-timeout t-ok 1.0 'timed-out))
       (test-equal #f (fiber-try-await t-ok 'still-running))
       (test-equal #f (fiber-await-timeout t-ok 0 'timed-out)))

     ;; Exception propagation through fiber-try-await and fiber-await-timeout
     (let ((t-err (fiber-async (lambda () (fiber-sleep! 0.005) (raise 'async-boom)))))
       (test-equal 'async-boom
                   (with-exception-catcher (lambda (e) e)
                     (lambda () (fiber-await-timeout t-err 1.0 'timed-out))))
       (test-equal 'async-boom
                   (with-exception-catcher (lambda (e) e)
                     (lambda () (fiber-try-await t-err 'pending)))))

     ;; Late fiber-task-channel materialization after completion is immediately closed
     (let ((t-fast (fiber-async (lambda () 'fast-val))))
       (test-equal 'fast-val (fiber-await t-fast))
       (let ((ch (fiber-task-channel t-fast)))
         (test-equal #t (fiber-channel-closed? ch))
         (test-equal 'closed-now
                     (fiber-select
                       (recv: ch (_) 'closed-now)
                       (default: 'still-open)))))

     ;; Multi-waiter broadcast on lazy fiber-task (1st parks directly, 2..6 materialize done-ch)
     (let ((gate (make-fiber-oneshot))
           (sum (make-atomic-fxbox 0)))
       (let ((t-slow (fiber-async (lambda () (fiber-oneshot-recv! gate) 77))))
         (with-nursery
          (lambda (nu)
            (let lp ((i 0))
              (if (fx< i 6)
                  (begin
                    (fiber-spawn
                     (lambda () (atomic-fxbox+/fetch! sum (fiber-await t-slow)))
                     nu)
                    (lp (fx+ i 1)))))
            (fiber-sleep! 0.005)
            (fiber-oneshot-send! gate 'go))))
       (test-equal 462 (atomic-fxbox-ref sum)))

     ;; Lazy fiber-promise: single-waiter fast path, multi-waiter broadcast, and late channel close
     (let ((p1 (make-fiber-promise))
           (got1 #f))
       (with-nursery
        (lambda (nu)
          (fiber-spawn (lambda () (set! got1 (fiber-promise-await p1))) nu)
          (fiber-yield)
          (test-equal #t (fiber-promise-deliver! p1 999))))
       (test-equal 999 got1)
       (let ((pch (fiber-promise-channel p1)))
         (test-equal #t (fiber-channel-closed? pch))
         (test-equal 'ready (fiber-select (recv: pch (_) 'ready) (default: 'open)))))

     (let ((p2 (make-fiber-promise))
           (sum2 (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 6)
                (begin
                  (fiber-spawn
                   (lambda () (atomic-fxbox+/fetch! sum2 (fiber-promise-await p2)))
                   nu)
                  (lp (fx+ i 1)))))
          (fiber-sleep! 0.005)
          (test-equal #t (fiber-promise-deliver! p2 50))))
       (test-equal 300 (atomic-fxbox-ref sum2)))

     ;; SMP single-waiter fiber-async + fiber-await race stress (300 tasks)
     (let ((t-sum (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 300)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((t (fiber-async (lambda () i))))
                       (atomic-fxbox+/fetch! t-sum (fiber-await t))))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 44850 (atomic-fxbox-ref t-sum)))

     ;; 5. Structured Dynamic Task Set (fiber-join-set)
     (test-equal #f (fiber-join-set? 42))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-spawn! 'bad (lambda () 1)) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-join-next! 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-try-join-next! 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-abort-all! 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-join-set 'bad) #f)))

     ;; Empty set, completion-order streaming, #f payload, and error isolation
     (let ((js (make-fiber-join-set)))
       (test-equal #t (fiber-join-set? js))
       (test-equal #t (fiber-join-set-empty? js))
       (test-equal 0 (fiber-join-set-len js))
       (test-equal #!eof (fiber-join-set-join-next! js))
       (test-equal 'none (fiber-join-set-try-join-next! js 'none))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-spawn! js 'bad) #f)))

       ;; Deterministic completion order via oneshot gates: fast -> #f -> slow
       (let ((g-mid (make-fiber-oneshot))
             (g-slow (make-fiber-oneshot)))
         (fiber-join-set-spawn! js (lambda () (fiber-oneshot-recv! g-slow) 'slow))
         (fiber-join-set-spawn! js (lambda () (fiber-oneshot-recv! g-mid) #f))
         (fiber-join-set-spawn! js (lambda () 'fast))
         (test-equal 3 (fiber-join-set-len js))
         (test-equal #f (fiber-join-set-empty? js))
         (let ((r1 (fiber-join-set-join-next! js)))
           (test-equal 'fast r1)
           (fiber-oneshot-send! g-mid #t)
           (let ((r2 (fiber-join-set-join-next! js)))
             (test-equal #f r2)
             (fiber-oneshot-send! g-slow #t)
             (let ((r3 (fiber-join-set-join-next! js)))
               (test-equal 'slow r3)))))
       (test-equal #!eof (fiber-join-set-join-next! js))
       (test-equal #t (fiber-join-set-empty? js))

       ;; Exception propagation does not poison subsequent tasks (deterministic order)
       (let ((g-surv (make-fiber-oneshot)))
         (fiber-join-set-spawn! js (lambda () (raise 'js-err)))
         (fiber-join-set-spawn! js (lambda () (fiber-oneshot-recv! g-surv) 'survived))
         (let ((e1 (with-exception-catcher (lambda (e) e) (lambda () (fiber-join-set-join-next! js)))))
           (test-equal 'js-err e1)
           (fiber-oneshot-send! g-surv #t)
           (test-equal 'survived (fiber-join-set-join-next! js)))))

     ;; Unbounded spawn-before-join (200 tasks) + concurrent multi-consumer join-next! drain
     (let ((js (make-fiber-join-set))
           (total (make-atomic-fxbox 0))
           (eof-seen (make-atomic-fxbox 0)))
       (let lp ((i 0))
         (if (fx< i 200)
             (begin
               (fiber-join-set-spawn! js (lambda () (if (fx= (fxand i 7) 0) (fiber-yield)) i))
               (lp (fx+ i 1)))))
       (with-nursery
        (lambda (nu)
          (let clp ((c 0))
            (if (fx< c 4)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let jlp ()
                       (let ((v (fiber-join-set-join-next! js)))
                         (if (eof-object? v)
                             (atomic-fxbox+/fetch! eof-seen 1)
                             (begin
                               (atomic-fxbox+/fetch! total v)
                               (jlp))))))
                   nu)
                  (clp (fx+ c 1)))))))
       (test-equal 19900 (atomic-fxbox-ref total))
       (test-equal 4 (atomic-fxbox-ref eof-seen))
       (test-equal #t (fiber-join-set-empty? js)))

     ;; with-fiber-join-set cooperative cancellation & zero-orphan drain on scope exception
     (let ((cleaned (make-atomic-fxbox 0))
           (caught #f))
       (set! caught
             (with-exception-catcher
              (lambda (e) e)
              (lambda ()
                (with-fiber-join-set
                 (lambda (js)
                   (let ((tok (fiber-join-set-cancel-token js)))
                     (let lp ((i 0))
                       (if (fx< i 8)
                           (begin
                             (fiber-join-set-spawn!
                              js
                              (lambda ()
                                (with-finally
                                 (lambda ()
                                   (fiber-cancel-token-wait! tok))
                                 (lambda ()
                                   (atomic-fxbox+/fetch! cleaned 1)))))
                             (lp (fx+ i 1)))))
                     (fiber-sleep! 0.005)
                     (raise 'joinset-scope-abort)))))))
       (test-equal 'joinset-scope-abort caught)
       (test-equal 8 (atomic-fxbox-ref cleaned)))

     ;; 6. Structured fiber-timeout helper: validation, zero-timeout, timely value (#f),
     ;;    exception propagation, and deterministic timeout firing
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-timeout -1 (lambda () 1)) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-timeout 'bad (lambda () 1)) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-timeout 0.1 'bad) #f)))
     (test-equal 'instant (fiber-timeout 0 (lambda () 'never) 'instant))
     (test-equal #f (fiber-timeout 0 (lambda () 'never)))
     (test-equal 123 (fiber-timeout 1.0 (lambda () 123) 'timed-out))
     (test-equal #f (fiber-timeout 1.0 (lambda () #f) 'timed-out))
     (test-equal 'timeout-boom
                 (with-exception-catcher
                  (lambda (e) e)
                  (lambda () (fiber-timeout 1.0 (lambda () (raise 'timeout-boom)) 'timed-out))))
     (let ((gate (make-fiber-oneshot)))
       (let ((res (fiber-timeout 0.01 (lambda () (fiber-oneshot-recv! gate) 'late) 'timed-out)))
         (fiber-oneshot-send! gate 'unblock)
         (test-equal 'timed-out res)))

     ;; Fast-path fiber-timeout SMP burst (200 tasks completing without timer allocation)
     (let ((ft-sum (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 200)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (atomic-fxbox+/fetch! ft-sum (fiber-timeout 5.0 (lambda () i) -1)))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 19900 (atomic-fxbox-ref ft-sum)))

     ;; 7. Symmetric fiber-promise-try-await & fiber-promise-await-timeout
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-promise-try-await 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-promise-await-timeout 'bad 0.1) #f)))
     (let ((p (make-fiber-promise)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-promise-await-timeout p -1) #f)))
       (test-equal 'pending (fiber-promise-try-await p 'pending))
       (test-equal #f (fiber-promise-try-await p))
       (test-equal 'to0 (fiber-promise-await-timeout p 0 'to0))
       (test-equal 'to5 (fiber-promise-await-timeout p 0.005 'to5))
       ;; Concurrent delivery wakes fiber-promise-await-timeout with #f payload accurately
       (let ((got 'unset)
             (started (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! started #t)
               (set! got (fiber-promise-await-timeout p 2.0 'to-never)))
             nu)
            (fiber-oneshot-recv! started)
            (fiber-yield)
            (fiber-promise-deliver! p #f)))
         (test-equal #f got))
       (test-equal #f (fiber-promise-try-await p 'pending))
       (test-equal #f (fiber-promise-await-timeout p 0 'to-never)))

     ;; Failed promise re-raises exception via both try-await and await-timeout
     (let ((pe (make-fiber-promise)))
       (fiber-promise-fail! pe 'prom-boom)
       (test-equal 'prom-boom
                   (with-exception-catcher (lambda (e) e)
                     (lambda () (fiber-promise-try-await pe 'pending))))
       (test-equal 'prom-boom
                   (with-exception-catcher (lambda (e) e)
                     (lambda () (fiber-promise-await-timeout pe 1.0 'to)))))

     ;; 8. Direct Zero-Channel Timed Await: sequential timeout stale-waiter cleanup +
     ;;    multi-waiter mixed timed/untimed broadcast on both fiber-task & fiber-promise
     (let* ((gate (make-fiber-oneshot))
            (t (fiber-async (lambda () (fiber-oneshot-recv! gate) 4242))))
       ;; Two sequential direct timeouts must each clean up waiter-fk cleanly
       (test-equal 'to1 (fiber-await-timeout t 0.002 'to1))
       (test-equal 'to2 (fiber-await-timeout t 0.002 'to2))
       ;; Third direct timed await parks and wakes cleanly on completion
       (let ((got 'unset)
             (ready (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! ready #t)
               (set! got (fiber-await-timeout t 2.0 'never)))
             nu)
            (fiber-oneshot-recv! ready)
            (fiber-yield)
            (fiber-oneshot-send! gate 'go)))
         (test-equal 4242 got)))

     ;; Multi-waiter mixed timed + untimed broadcast on fiber-task (6 waiters)
     (let* ((gate (make-fiber-oneshot))
            (t (fiber-async (lambda () (fiber-oneshot-recv! gate) 33)))
            (sum (make-atomic-fxbox 0))
            (ready (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 6)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (atomic-fxbox+/fetch! ready 1)
                     (let ((v (if (fx= (fxand i 1) 0)
                                  (fiber-await-timeout t 2.0 -1000)
                                  (fiber-await t))))
                       (atomic-fxbox+/fetch! sum v)))
                   nu)
                  (lp (fx+ i 1)))))
          (let wait-ready ()
            (if (fx< (atomic-fxbox-ref ready) 6)
                (begin (fiber-yield) (wait-ready))))
          (fiber-yield)
          (fiber-oneshot-send! gate 'go)))
       (test-equal 198 (atomic-fxbox-ref sum)))

     ;; Direct zero-channel timed fiber-promise-await-timeout: sequential cleanup +
     ;; 6-waiter mixed timed/untimed broadcast + 100-promise concurrent race stress
     (let ((p (make-fiber-promise)))
       (test-equal 'pto1 (fiber-promise-await-timeout p 0.002 'pto1))
       (test-equal 'pto2 (fiber-promise-await-timeout p 0.002 'pto2))
       (let ((sum (make-atomic-fxbox 0))
             (ready (make-atomic-fxbox 0)))
         (with-nursery
          (lambda (nu)
            (let lp ((i 0))
              (if (fx< i 6)
                  (begin
                    (fiber-spawn
                     (lambda ()
                       (atomic-fxbox+/fetch! ready 1)
                       (let ((v (if (fx= (fxand i 1) 0)
                                    (fiber-promise-await-timeout p 2.0 -1000)
                                    (fiber-promise-await p))))
                         (atomic-fxbox+/fetch! sum v)))
                     nu)
                    (lp (fx+ i 1)))))
            (let wait-ready ()
              (if (fx< (atomic-fxbox-ref ready) 6)
                  (begin (fiber-yield) (wait-ready))))
            (fiber-yield)
            (fiber-promise-deliver! p 40)))
         (test-equal 240 (atomic-fxbox-ref sum))))

     (let ((ok-cnt (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 100)
                (let ((p (make-fiber-promise)))
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand i 3) 0) (fiber-yield))
                     (fiber-promise-deliver! p i))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (let ((r (fiber-promise-await-timeout p 2.0 'to)))
                       (if (fx= r i)
                           (atomic-fxbox+/fetch! ok-cnt 1))))
                   nu)
                  (lp (fx+ i 1)))))))
       (test-equal 100 (atomic-fxbox-ref ok-cnt)))

     ;; 9. Timed fiber-join-set-join-next-timeout!: validation, done-val vs timeout-val,
     ;;    #f payload, exception propagation, and skip-dead wakeup to live joiner
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-join-next-timeout! 'bad 0.1) #f)))
     (let ((js (make-fiber-join-set)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-join-next-timeout! js -1) #f)))
       (test-equal #!eof (fiber-join-set-join-next-timeout! js 0.1))
       (test-equal 'all-done (fiber-join-set-join-next-timeout! js 0.1 'all-done 'timed-out))
       (let ((g1 (make-fiber-oneshot))
             (g2 (make-fiber-oneshot)))
         (fiber-join-set-spawn! js (lambda () (fiber-oneshot-recv! g1) #f))
         (fiber-join-set-spawn! js (lambda () (fiber-oneshot-recv! g2) (raise 'js-to-err)))
         (test-equal 'to0 (fiber-join-set-join-next-timeout! js 0 'done 'to0))
         (test-equal 'to5 (fiber-join-set-join-next-timeout! js 0.005 'done 'to5))
         ;; Concurrent timed waiter A times out while live joiner B receives g1's #f result!
         (let ((a-res 'unset)
               (b-res 'unset)
               (a-ready (make-fiber-oneshot))
               (b-ready (make-fiber-oneshot)))
           (with-nursery
            (lambda (nu)
              (fiber-spawn
               (lambda ()
                 (fiber-oneshot-send! a-ready #t)
                 (set! a-res (fiber-join-set-join-next-timeout! js 0.005 'done 'to-a)))
               nu)
              (fiber-spawn
               (lambda ()
                 (fiber-oneshot-send! b-ready #t)
                 (set! b-res (fiber-join-set-join-next-timeout! js 2.0 'done 'to-b)))
               nu)
              (fiber-oneshot-recv! a-ready)
              (fiber-oneshot-recv! b-ready)
              (fiber-sleep! 0.030)
              (fiber-oneshot-send! g1 #t)))
           (test-equal 'to-a a-res)
           (test-equal #f b-res))
         ;; Second task re-raises exception cleanly through join-next-timeout!
         (fiber-oneshot-send! g2 #t)
         (test-equal 'js-to-err
                     (with-exception-catcher (lambda (e) e)
                       (lambda () (fiber-join-set-join-next-timeout! js 2.0 'done 'to))))
         (test-equal 'done (fiber-join-set-join-next-timeout! js 0.1 'done 'to))))

     ;; 10. Bounded worker pool admission control (`fiber-pool-closed?`,
     ;;     `fiber-pool-try-submit!`, `fiber-pool-submit-timeout!`)
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-closed? 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-try-submit! 'bad (lambda () 1)) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-submit-timeout! 'bad (lambda () 1) 0.1) #f)))
     (let ((pool (make-fiber-pool 1 1)))
       (test-equal #f (fiber-pool-closed? pool))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-try-submit! pool 'not-proc) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-submit-timeout! pool (lambda () 1) -0.1) #f)))
       (let ((started (make-fiber-oneshot))
             (gate (make-fiber-oneshot)))
         ;; Job 1 occupies the single worker; Job 2 fills the 1-slot queue
         (let* ((t1 (fiber-pool-try-submit! pool
                                            (lambda ()
                                              (fiber-oneshot-send! started #t)
                                              (fiber-oneshot-recv! gate)
                                              'job1)))
                (_ (fiber-oneshot-recv! started))
                (t2 (fiber-pool-try-submit! pool (lambda () 'job2) 'full)))
           (test-equal #t (fiber-task? t1))
           (test-equal #t (fiber-task? t2))
           ;; Queue is now full: try-submit! returns full-val immediately; submit-timeout! expires cleanly
           (test-equal #f (fiber-pool-try-submit! pool (lambda () 'drop)))
           (test-equal 'full-now (fiber-pool-try-submit! pool (lambda () 'drop) 'full-now))
           (test-equal 'to0 (fiber-pool-submit-timeout! pool (lambda () 'drop) 0 'to0))
           (test-equal 'to5 (fiber-pool-submit-timeout! pool (lambda () 'drop) 0.005 'to5))
           ;; Blocked submit-timeout! succeeds once gate releases worker capacity
           (let ((t3 'unset)
                 (sub-ready (make-fiber-oneshot)))
             (with-nursery
              (lambda (nu)
                (fiber-spawn
                 (lambda ()
                   (fiber-oneshot-send! sub-ready #t)
                   (set! t3 (fiber-pool-submit-timeout! pool (lambda () 'job3) 2.0 'to-never)))
                 nu)
                (fiber-oneshot-recv! sub-ready)
                (fiber-yield)
                (fiber-oneshot-send! gate #t)))
             (test-equal #t (fiber-task? t3))
             (test-equal 'job1 (fiber-await t1))
             (test-equal 'job2 (fiber-await t2))
             (test-equal 'job3 (fiber-await t3)))))
       ;; Concurrent submit-timeout! timing out while fiber-pool-close! waits for pending == 0
       (let ((started2 (make-fiber-oneshot))
             (gate2 (make-fiber-oneshot))
             (sub-res 'unset)
             (sub-ready (make-fiber-oneshot))
             (sub-done (make-fiber-oneshot)))
         (let* ((ta (fiber-pool-submit! pool
                                        (lambda ()
                                          (fiber-oneshot-send! started2 #t)
                                          (fiber-oneshot-recv! gate2)
                                          'a)))
                (_ (fiber-oneshot-recv! started2))
                (tb (fiber-pool-submit! pool (lambda () 'b))))
           (with-nursery
            (lambda (nu)
              (fiber-spawn
               (lambda ()
                 (fiber-oneshot-send! sub-ready #t)
                 (set! sub-res
                       (with-exception-catcher
                        (lambda (e) 'closed-first)
                        (lambda ()
                          (fiber-pool-submit-timeout! pool (lambda () 'c) 0.02 'timed-out))))
                 (fiber-oneshot-send! sub-done #t))
               nu)
              (fiber-spawn
               (lambda ()
                 (fiber-oneshot-recv! sub-ready)
                 (fiber-sleep! 0.005)
                 (fiber-pool-close! pool))
               nu)
              (fiber-oneshot-recv! sub-done)
              (fiber-oneshot-send! gate2 #t)))
           (test-assert (or (eq? sub-res 'timed-out) (eq? sub-res 'closed-first)))
           (test-equal 'a (fiber-await ta))
           (test-equal 'b (fiber-await tb))))
       (test-equal #t (fiber-pool-closed? pool))
       ;; Submitting to closed pool raises for both try-submit! and submit-timeout!
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-try-submit! pool (lambda () 1)) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-submit-timeout! pool (lambda () 1) 0.1) #f))))

     ;; 11. Structured timeout combinators: `fiber-join-all-timeout` & `fiber-race-timeout`
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-all-timeout 'bad 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-all-timeout (list 'bad) 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-all-timeout '() -1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-race-timeout '() 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-race-timeout 'bad 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-race-timeout (list (lambda () 1)) -1) #f)))

     ;; join-all-timeout: empty, 0-timeout, ordered results (including #f), fast-fail error, and timeout
     (test-equal '() (fiber-join-all-timeout '() 0 'to))
     (test-equal 'to0 (fiber-join-all-timeout (list (lambda () 1)) 0 'to0))
     (test-equal (list 10 #f 30)
                 (fiber-join-all-timeout
                  (list (lambda () (fiber-yield) 10)
                        (lambda () #f)
                        (lambda () (fiber-yield) 30))
                  2.0
                  'to))
     (let ((g (make-fiber-oneshot)))
       (test-equal 'ja-boom
                   (with-exception-catcher
                    (lambda (e) e)
                    (lambda ()
                      (fiber-join-all-timeout
                       (list (lambda () (fiber-oneshot-recv! g) 'slow)
                             (lambda () (raise 'ja-boom)))
                       2.0
                       'to))))
       (fiber-oneshot-send! g #t))
     (let ((g (make-fiber-oneshot)))
       (let ((res (fiber-join-all-timeout
                   (list (lambda () 1)
                         (lambda () (fiber-oneshot-recv! g) 2))
                   0.008
                   'ja-timeout)))
         (fiber-oneshot-send! g #t)
         (test-equal 'ja-timeout res)))

     ;; race-timeout: 0-timeout, fastest wins (including #f), hedged survives partial errors, all-fail raises, timeout
     (test-equal 'to0 (fiber-race-timeout (list (lambda () 1)) 0 'to0))
     (let ((g (make-fiber-oneshot)))
       (let ((res (fiber-race-timeout
                   (list (lambda () (fiber-oneshot-recv! g) 'slow)
                         (lambda () #f))
                   2.0
                   'to)))
         (fiber-oneshot-send! g #t)
         (test-equal #f res)))
     (test-equal 'hedged-ok
                 (fiber-race-timeout
                  (list (lambda () (raise 'flaky-1))
                        (lambda () (fiber-yield) (raise 'flaky-2))
                        (lambda () (fiber-sleep! 0.006) 'hedged-ok))
                  2.0
                  'to))
     (test-equal 'all-fail-err
                 (with-exception-catcher
                  (lambda (e) e)
                  (lambda ()
                    (fiber-race-timeout
                     (list (lambda () (raise 'all-fail-err))
                           (lambda () (fiber-yield) (raise 'all-fail-err)))
                     2.0
                     'to))))
     (let ((g1 (make-fiber-oneshot))
           (g2 (make-fiber-oneshot)))
       (let ((res (fiber-race-timeout
                   (list (lambda () (fiber-oneshot-recv! g1) 'a)
                         (lambda () (fiber-oneshot-recv! g2) 'b))
                   0.008
                   'race-to)))
         (fiber-oneshot-send! g1 #t)
         (fiber-oneshot-send! g2 #t)
         (test-equal 'race-to res)))

     ;; 12. Batched worker pool submission (`fiber-pool-submit-batch!`)
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-submit-batch! 'bad '()) #f)))
     (let ((pool (make-fiber-pool 4 32)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-submit-batch! pool 'bad) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-submit-batch! pool (list 'not-proc)) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-submit-batch! pool (vector 'not-proc)) #f)))
       ;; Empty list & empty vector return matching empty container
       (test-equal '() (fiber-pool-submit-batch! pool '()))
       (test-equal '#() (fiber-pool-submit-batch! pool '#()))
       ;; List submission preserving exact order across 80 jobs (> queue-cap=32!)
       (let* ((thunks (let mk ((i 0) (acc '()))
                        (if (fx= i 80)
                            (reverse acc)
                            (let ((idx i))
                              (mk (fx+ i 1) (cons (lambda () (fx* idx 3)) acc))))))
              (tasks (fiber-pool-submit-batch! pool thunks)))
         (test-equal 80 (length tasks))
         (let chk ((ts tasks) (i 0))
           (if (pair? ts)
               (begin
                 (test-equal (fx* i 3) (fiber-await (car ts)))
                 (chk (cdr ts) (fx+ i 1))))))
       ;; Vector submission preserving exact order + exception isolation per job
       (let* ((vthunks (vector (lambda () 'v0)
                               (lambda () (raise 'v1-err))
                               (lambda () #f)
                               (lambda () 'v3)))
              (vtasks (fiber-pool-submit-batch! pool vthunks)))
         (test-equal #t (vector? vtasks))
         (test-equal 4 (vector-length vtasks))
         (test-equal 'v0 (fiber-await (vector-ref vtasks 0)))
         (test-equal 'v1-err (with-exception-catcher (lambda (e) e) (lambda () (fiber-await (vector-ref vtasks 1)))))
         (test-equal #f (fiber-await (vector-ref vtasks 2)))
         (test-equal 'v3 (fiber-await (vector-ref vtasks 3))))
       (fiber-pool-close! pool)
       ;; Post-close batch submit raises even for empty batch
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-submit-batch! pool '()) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-pool-submit-batch! pool (vector (lambda () 1))) #f))))

     ;; 13. Dynamic task set batch spawn, exception-safe drain-ready!, and join-all!
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-spawn-batch! 'bad '()) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-drain-ready! 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-join-all! 'bad) #f)))
     (let ((js (make-fiber-join-set)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-spawn-batch! js 'not-list) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-spawn-batch! js (list 'bad)) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-spawn-batch! js (vector 'bad)) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-drain-ready! js -1) #f)))
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-join-set-join-all! js -1) #f)))
       ;; Empty batch & empty drain / join-all
       (test-equal 0 (fiber-join-set-spawn-batch! js '()))
       (test-equal 0 (fiber-join-set-spawn-batch! js '#()))
       (test-equal '() (fiber-join-set-drain-ready! js))
       (test-equal '() (fiber-join-set-join-all! js))
       ;; Deterministic order: OK(10) -> ERR('mid-boom) -> OK(20)
       ;; Verifies drain-ready! returns '(10) FIRST without losing ERR or trailing 20!
       (let ((g1 (make-fiber-oneshot))
             (g2 (make-fiber-oneshot)))
         (test-equal 3
                     (fiber-join-set-spawn-batch!
                      js
                      (list (lambda () 10)
                            (lambda () (fiber-oneshot-recv! g1) (raise 'mid-boom))
                            (lambda () (fiber-oneshot-recv! g2) 20))))
         (test-equal 3 (fiber-join-set-len js))
         ;; Wait deterministically until 10 completes, then release ERR, then release 20
         (let wait-ok ()
           (let ((b (fiber-join-set-drain-ready! js)))
             (if (null? b)
                 (begin (fiber-yield) (wait-ok))
                 (test-equal '(10) b))))
         (fiber-oneshot-send! g1 #t)
         (let wait-err ()
           (let ((r (with-exception-catcher
                     (lambda (e) (cons 'caught e))
                     (lambda () (fiber-join-set-drain-ready! js)))))
             (if (null? r)
                 (begin (fiber-yield) (wait-err))
                 (test-equal '(caught . mid-boom) r))))
         (fiber-oneshot-send! g2 #t)
         (test-equal '(20) (fiber-join-set-join-all! js 2.0 'to))
         (test-equal #t (fiber-join-set-empty? js)))
       ;; Vector batch spawn of 200 tasks + `fiber-join-set-join-all!` (including #f values)
       (let ((vthunks (make-vector 200 #f)))
         (let fill ((i 0))
           (if (fx< i 200)
               (let ((idx i))
                 (vector-set! vthunks i (lambda () (if (fx= idx 0) #f idx)))
                 (fill (fx+ i 1)))))
         (test-equal 200 (fiber-join-set-spawn-batch! js vthunks))
         (let ((all (fiber-join-set-join-all! js 5.0 'to)))
           (test-equal 200 (length all))
           (let ((s 0) (has-false? #f))
             (for-each (lambda (v)
                         (if (eq? v #f)
                             (set! has-false? #t)
                             (set! s (fx+ s v))))
                       all)
             (test-equal #t has-false?)
             (test-equal 19900 s))))
       ;; Timed `fiber-join-set-join-all!` expires cleanly when a task stays pending
       (let ((gate (make-fiber-oneshot)))
         (fiber-join-set-spawn! js (lambda () (fiber-oneshot-recv! gate) 'late))
         (test-equal 'all-to (fiber-join-set-join-all! js 0.008 'all-to))
         (fiber-oneshot-send! gate #t)
         (test-equal '(late) (fiber-join-set-join-all! js 2.0 'to))))

     ;; Unified waiter kernel mixed-queue wake & close-drain regression:
     ;; concurrently parks untimed, timed, and select waiters across unbounded
     ;; channels, join-sets, semaphores, notify, watch, and broadcast.
     (let ((uch (make-fiber-unbounded-channel)))
       (with-nursery
        (lambda (nu)
          (let ((t1 (fiber-async (lambda () (fiber-unbounded-recv! uch)) nu))
                (t2 (fiber-async (lambda () (fiber-unbounded-recv-timeout! uch 0.002 'to)) nu))
                (t3 (fiber-async (lambda () (fiber-unbounded-recv-timeout! uch 2.0 'to)) nu))
                (t4 (fiber-async (lambda () (fiber-select (recv: uch (v) v))) nu)))
            (test-equal 'to (fiber-await t2))
            (fiber-sleep! 0.005)
            (fiber-unbounded-close! uch)
            (test-equal #!eof (fiber-await t1))
            (test-equal #!eof (fiber-await t3))
            (test-equal #!eof (fiber-await t4))))))

     (let ((sem (make-fiber-semaphore 0))
           (ntf (make-fiber-notify))
           (wch (make-fiber-watch 0))
           (bc  (make-fiber-broadcast 8)))
       (let ((wrx (fiber-watch-subscribe wch))
             (brx (fiber-broadcast-subscribe bc)))
         (with-nursery
          (lambda (nu)
            (let ((s1 (fiber-async (lambda () (fiber-semaphore-acquire-timeout! sem 0.002)) nu))
                  (s2 (fiber-async (lambda () (fiber-semaphore-acquire-timeout! sem 2.0)) nu))
                  (n1 (fiber-async (lambda () (fiber-notify-wait! ntf 0.002)) nu))
                  (n2 (fiber-async (lambda () (fiber-notify-wait! ntf 2.0)) nu))
                  (w1 (fiber-async (lambda () (fiber-select (recv: wrx (v) v))) nu))
                  (b1 (fiber-async (lambda () (fiber-select (recv: brx (v) v))) nu)))
              (test-equal #f (fiber-await s1))
              (test-equal #f (fiber-await n1))
              (fiber-sleep! 0.005)
              (fiber-semaphore-release! sem 1)
              (fiber-notify-one! ntf)
              (fiber-watch-send! wch 77)
              (fiber-broadcast-send! bc 88)
              (test-equal #t (fiber-await s2))
              (test-equal #t (fiber-await n2))
              (test-equal 77 (fiber-await w1))
              (test-equal 88 (fiber-await b1))))))))
   workers: w))

;;;============================================================================

;;;============================================================================

;;; File: "sync.scm"

;;; (gambit fiber) — Async/Await, Semaphore, Mutex, Barrier & Timeout Tests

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

;; Lock-free fiber-mutex: validation, double-unlock guard, exception-safe
;; unwind release, and 40-fiber x 50-op = 2,000 strict mutual exclusion stress.
(let ((m (make-fiber-mutex)))
  (test-equal #t (fiber-mutex? m))
  (test-equal #f (fiber-mutex? 'not-mtx))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-try-lock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-lock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-unlock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-mutex 'bad (lambda () 1)) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-mutex m 'bad) #f)))
  ;; Unlocking an unlocked mutex must raise an error
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-unlock! m) #f)))
  (test-equal #t (fiber-mutex-try-lock! m))
  (test-equal #f (fiber-mutex-try-lock! m))
  (fiber-mutex-unlock! m)
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-mutex-unlock! m) #f))))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (mtx (make-fiber-mutex))
       (cur-active (make-atomic-fxbox 0))
       (max-active (make-atomic-fxbox 0))
       (non-atomic-sum 0)
       (unwind-err #f)
       (post-unwind-locked? #f))
  (run-fibers
   (lambda ()
     ;; Exception inside with-fiber-mutex must release the mutex cleanly
     (set! unwind-err
       (with-exception-catcher
        (lambda (e) e)
        (lambda ()
          (with-fiber-mutex mtx (lambda () (raise 'mtx-boom))))))
     (set! post-unwind-locked? (fiber-mutex-try-lock! mtx))
     (if post-unwind-locked? (fiber-mutex-unlock! mtx))
     ;; 40 fibers x 50 critical sections = 2,000 strictly serialized updates
     (with-nursery
      (lambda (n)
        (let lp ((i 0))
          (if (fx< i 40)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let inner ((k 0))
                     (if (fx< k 50)
                         (begin
                           (with-fiber-mutex
                            mtx
                            (lambda ()
                              (let ((now (fx+ (atomic-fxbox+/fetch! cur-active 1) 1)))
                                (let mx ()
                                  (let ((m (atomic-fxbox-ref max-active)))
                                    (if (fx> now m)
                                        (if (not (fx= (atomic-fxbox-compare-and-swap! max-active m now) m))
                                            (mx)))))
                                (let ((prev non-atomic-sum))
                                  (if (fx= (fxand k 7) 0) (fiber-yield))
                                  (set! non-atomic-sum (fx+ prev 1)))
                                (atomic-fxbox+/fetch! cur-active -1))))
                           (inner (fx+ k 1))))))
                 n)
                (lp (fx+ i 1))))))))
   workers: w)
  (test-equal 'mtx-boom unwind-err)
  (test-equal #t post-unwind-locked?)
  (test-equal 1 (atomic-fxbox-ref max-active))
  (test-equal 0 (atomic-fxbox-ref cur-active))
  (test-equal 2000 non-atomic-sum))

;; Reusable multi-generation fiber-barrier: validation, parties=1 fast path,
;; and 8 fibers x 5 consecutive generations verifying exact single-leader
;; election per generation and strict lockstep phase ordering.
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-barrier 0) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-barrier -3) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-barrier 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-barrier-wait! 'bad) #f)))
(let ((b1 (make-fiber-barrier 1)))
  (test-equal #t (fiber-barrier? b1))
  (test-equal #t (fiber-barrier-wait! b1))
  (test-equal #t (fiber-barrier-wait! b1)))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (parties 8)
       (gens 5)
       (bar (make-fiber-barrier parties))
       (phase-marks (make-vector parties -1))
       (gen-leaders (make-vector gens 0))
       (total-leaders (make-atomic-fxbox 0))
       (ordering-errors (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        (let lp ((id 0))
          (if (fx< id parties)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let glp ((g 0))
                     (if (fx< g gens)
                         (begin
                           (if (fx= (fxand (fx+ id g) 3) 0) (fiber-yield))
                           (vector-set! phase-marks id g)
                           (let ((leader? (fiber-barrier-wait! bar)))
                             (if leader?
                                 (begin
                                   (atomic-fxbox+/fetch! total-leaders 1)
                                   (vector-set! gen-leaders g
                                                (fx+ (vector-ref gen-leaders g) 1))))
                             ;; Every party must have recorded phase >= g before anyone exits gen g
                             (let chk ((j 0))
                               (if (fx< j parties)
                                   (begin
                                     (if (fx< (vector-ref phase-marks j) g)
                                         (atomic-fxbox+/fetch! ordering-errors 1))
                                     (chk (fx+ j 1)))))
                             ;; Second barrier ensures all readers finish checking gen g before g+1 writes
                             (fiber-barrier-wait! bar)
                             (glp (fx+ g 1)))))))
                 n)
                (lp (fx+ id 1))))))))
   workers: w)
  (test-equal gens (atomic-fxbox-ref total-leaders))
  (test-equal 0 (atomic-fxbox-ref ordering-errors))
  (let chk ((g 0))
    (if (fx< g gens)
        (begin
          (test-equal 1 (vector-ref gen-leaders g))
          (chk (fx+ g 1))))))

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

;; Writer-fair lock-free fiber-rwlock: validation, double/cross-unlock guards,
;; writer-fairness (queued writer blocks new fast-path readers), exception-safe
;; unwind release, and 24-reader + 8-writer multi-core exclusion & zero torn reads.
(let ((rw (make-fiber-rwlock)))
  (test-equal #t (fiber-rwlock? rw))
  (test-equal #f (fiber-rwlock? 'not-rw))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-try-read-lock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-lock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-unlock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-try-write-lock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-lock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-unlock! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-read-lock 'bad (lambda () 1)) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-write-lock rw 'bad) #f)))
  ;; Double-unlock & cross-unlock must raise errors
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-unlock! rw) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-unlock! rw) #f)))
  ;; Multiple concurrent readers block writers; cross-unlock rejected
  (test-equal #t (fiber-rwlock-try-read-lock! rw))
  (test-equal #t (fiber-rwlock-try-read-lock! rw))
  (test-equal #f (fiber-rwlock-try-write-lock! rw))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-unlock! rw) #f)))
  (fiber-rwlock-read-unlock! rw)
  (test-equal #f (fiber-rwlock-try-write-lock! rw))
  (fiber-rwlock-read-unlock! rw)
  ;; Exclusive writer blocks readers and other writers; cross-unlock rejected
  (test-equal #t (fiber-rwlock-try-write-lock! rw))
  (test-equal #f (fiber-rwlock-try-read-lock! rw))
  (test-equal #f (fiber-rwlock-try-write-lock! rw))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-read-unlock! rw) #f)))
  (fiber-rwlock-write-unlock! rw)
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-rwlock-write-unlock! rw) #f))))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (rw (make-fiber-rwlock))
       (active-r (make-atomic-fxbox 0))
       (active-w (make-atomic-fxbox 0))
       (overlap-errs (make-atomic-fxbox 0))
       (torn-reads (make-atomic-fxbox 0))
       (reads-done (make-atomic-fxbox 0))
       (shared-a 0)
       (shared-b 0)
       (r-unwind-err #f)
       (w-unwind-err #f)
       (writer-fair-blocked? #f))
  (run-fibers
   (lambda ()
     ;; 1. Exception unwind releases both read and write locks cleanly
     (set! r-unwind-err
       (with-exception-catcher
        (lambda (e) e)
        (lambda () (with-fiber-read-lock rw (lambda () (raise 'rw-r-boom))))))
     (set! w-unwind-err
       (with-exception-catcher
        (lambda (e) e)
        (lambda () (with-fiber-write-lock rw (lambda () (raise 'rw-w-boom))))))
     ;; 2. Writer-fairness: queued writer blocks new fast-path try-read-lock!
     (let ((writer-ran? #f))
       (with-nursery
        (lambda (n)
          (fiber-rwlock-read-lock! rw)
          (fiber-spawn
           (lambda ()
             (with-fiber-write-lock rw (lambda () (set! writer-ran? #t))))
           n)
          (fiber-sleep! 0.01)
          (set! writer-fair-blocked? (not (fiber-rwlock-try-read-lock! rw)))
          (fiber-rwlock-read-unlock! rw)))
       (test-equal #t writer-ran?))
     ;; 3. Multi-core stress: 24 readers x 60 + 8 writers x 25 = 200 writes, 1440 reads
     (with-nursery
      (lambda (n)
        (let rlp ((i 0))
          (if (fx< i 24)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let inner ((k 0))
                     (if (fx< k 60)
                         (begin
                           (with-fiber-read-lock
                            rw
                            (lambda ()
                              (atomic-fxbox+/fetch! active-r 1)
                              (if (not (fx= (atomic-fxbox-ref active-w) 0))
                                  (atomic-fxbox+/fetch! overlap-errs 1))
                              (let ((a shared-a))
                                (if (fx= (fxand k 7) 0) (fiber-yield))
                                (let ((b shared-b))
                                  (if (not (fx= a b))
                                      (atomic-fxbox+/fetch! torn-reads 1))))
                              (atomic-fxbox+/fetch! active-r -1)
                              (atomic-fxbox+/fetch! reads-done 1)))
                           (inner (fx+ k 1))))))
                 n)
                (rlp (fx+ i 1)))))
        (let wlp ((i 0))
          (if (fx< i 8)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let inner ((k 0))
                     (if (fx< k 25)
                         (begin
                           (with-fiber-write-lock
                            rw
                            (lambda ()
                              (let ((nw (fx+ (atomic-fxbox+/fetch! active-w 1) 1)))
                                (if (or (not (fx= nw 1))
                                        (not (fx= (atomic-fxbox-ref active-r) 0)))
                                    (atomic-fxbox+/fetch! overlap-errs 1))
                                (let ((next (fx+ shared-a 1)))
                                  (set! shared-a next)
                                  (if (fx= (fxand k 3) 0) (fiber-yield))
                                  (set! shared-b next))
                                (atomic-fxbox+/fetch! active-w -1))))
                           (inner (fx+ k 1))))))
                 n)
                (wlp (fx+ i 1))))))))
   workers: w)
  (test-equal 'rw-r-boom r-unwind-err)
  (test-equal 'rw-w-boom w-unwind-err)
  (test-equal #t writer-fair-blocked?)
  (test-equal 0 (atomic-fxbox-ref overlap-errs))
  (test-equal 0 (atomic-fxbox-ref torn-reads))
  (test-equal 0 (atomic-fxbox-ref active-r))
  (test-equal 0 (atomic-fxbox-ref active-w))
  (test-equal 1440 (atomic-fxbox-ref reads-done))
  (test-equal 200 shared-a)
  (test-equal 200 shared-b))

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

;; Fiber condition variable (fiber-condvar): validation, unlocked-mutex check,
;; timeout: 0 & 0.015s re-acquiring mutex, early-cancelled 10s timeout on signal,
;; broadcast wakeup to 12 parked waiters, and 4x100 producer-consumer bounded
;; buffer built strictly on fiber-mutex + two fiber-condvars.
(let ((cv (make-fiber-condvar))
      (mtx (make-fiber-mutex)))
  (test-equal #t (fiber-condvar? cv))
  (test-equal #f (fiber-condvar? 'not-cv))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-condvar-wait! 'bad mtx) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-condvar-wait! cv 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-condvar-wait! cv mtx -1) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-condvar-signal! 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-condvar-broadcast! 'bad) #f)))
  ;; Waiting with an unlocked mutex must raise an error
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-condvar-wait! cv mtx) #f))))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (to0-res 'unset)
       (to0-held? #f)
       (to15-res 'unset)
       (to15-held? #f)
       (sig-res 'unset)
       (sig-held? #f)
       (bcast-woken (make-atomic-fxbox 0))
       (pc-sum (make-atomic-fxbox 0))
       (pc-cnt (make-atomic-fxbox 0))
       (t0 (real-time)))
  (run-fibers
   (lambda ()
     ;; 1. Timeout 0 & 0.015s return #f and guarantee mutex is re-acquired
     (let ((cv (make-fiber-condvar))
           (mtx (make-fiber-mutex)))
       (with-fiber-mutex
        mtx
        (lambda ()
          (set! to0-res (fiber-condvar-wait! cv mtx 0))
          (set! to0-held? (not (fiber-mutex-try-lock! mtx)))
          (set! to15-res (fiber-condvar-wait! cv mtx 0.015))
          (set! to15-held? (not (fiber-mutex-try-lock! mtx))))))
     ;; 2. Signal wakes waiter with 10s timeout in <0.5s, returns #t & holds mutex
     (let ((cv (make-fiber-condvar))
           (mtx (make-fiber-mutex))
           (ready? #f))
       (with-nursery
        (lambda (n)
          (fiber-spawn
           (lambda ()
             (fiber-sleep! 0.008)
             (with-fiber-mutex
              mtx
              (lambda ()
                (set! ready? #t)
                (fiber-condvar-signal! cv))))
           n)
          (with-fiber-mutex
           mtx
           (lambda ()
             (let lp ()
               (if (not ready?)
                   (begin
                     (set! sig-res (fiber-condvar-wait! cv mtx 10.0))
                     (lp))))
             (set! sig-held? (not (fiber-mutex-try-lock! mtx))))))))
     ;; 3. Broadcast wakes all 12 parked waiters simultaneously
     (let ((cv (make-fiber-condvar))
           (mtx (make-fiber-mutex))
           (go? #f)
           (parked (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (n)
          (let lp ((i 0))
            (if (fx< i 12)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (with-fiber-mutex
                      mtx
                      (lambda ()
                        (atomic-fxbox+/fetch! parked 1)
                        (let wait ()
                          (if (not go?)
                              (begin
                                (fiber-condvar-wait! cv mtx)
                                (wait))))
                        (atomic-fxbox+/fetch! bcast-woken 1))))
                   n)
                  (lp (fx+ i 1)))))
          (let wait-all ()
            (if (fx< (atomic-fxbox-ref parked) 12)
                (begin (fiber-yield) (wait-all))))
          (with-fiber-mutex
           mtx
           (lambda ()
             (set! go? #t)
             (fiber-condvar-broadcast! cv))))))
     ;; 4. Bounded buffer (cap = 4): 4 producers x 100 items, 4 consumers via mutex + 2 condvars
     (let ((mtx (make-fiber-mutex))
           (not-full (make-fiber-condvar))
           (not-empty (make-fiber-condvar))
           (buf (make-vector 4 0))
           (hd 0)
           (tl 0)
           (cnt 0)
           (done-prods 0))
       (with-nursery
        (lambda (n)
          (let plp ((id 0))
            (if (fx< id 4)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let inner ((k 0))
                       (if (fx< k 100)
                           (begin
                             (with-fiber-mutex
                              mtx
                              (lambda ()
                                (let wait-space ()
                                  (if (fx= cnt 4)
                                      (begin (fiber-condvar-wait! not-full mtx) (wait-space))))
                                (vector-set! buf tl k)
                                (set! tl (fxmodulo (fx+ tl 1) 4))
                                (set! cnt (fx+ cnt 1))
                                (fiber-condvar-signal! not-empty)))
                             (inner (fx+ k 1)))))
                     (with-fiber-mutex
                      mtx
                      (lambda ()
                        (set! done-prods (fx+ done-prods 1))
                        (if (fx= done-prods 4)
                            (fiber-condvar-broadcast! not-empty)))))
                   n)
                  (plp (fx+ id 1)))))
          (let clp ((id 0))
            (if (fx< id 4)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let inner ((lsum 0) (lcnt 0))
                       (let ((val
                              (with-fiber-mutex
                               mtx
                               (lambda ()
                                 (let wait-item ()
                                   (cond
                                     ((fx> cnt 0)
                                      (let ((v (vector-ref buf hd)))
                                        (set! hd (fxmodulo (fx+ hd 1) 4))
                                        (set! cnt (fx- cnt 1))
                                        (fiber-condvar-signal! not-full)
                                        v))
                                     ((fx= done-prods 4)
                                      #!eof)
                                     (else
                                      (fiber-condvar-wait! not-empty mtx)
                                      (wait-item))))))))
                         (if (eof-object? val)
                             (begin
                               (atomic-fxbox+/fetch! pc-sum lsum)
                               (atomic-fxbox+/fetch! pc-cnt lcnt))
                             (inner (fx+ lsum val) (fx+ lcnt 1))))))
                   n)
                  (clp (fx+ id 1)))))))))
   workers: w)
  (test-equal #f to0-res)
  (test-equal #t to0-held?)
  (test-equal #f to15-res)
  (test-equal #t to15-held?)
  (test-equal #t sig-res)
  (test-equal #t sig-held?)
  (test-equal #t (< (- (real-time) t0) 0.5))
  (test-equal 12 (atomic-fxbox-ref bcast-woken))
  (test-equal 400 (atomic-fxbox-ref pc-cnt))
  (test-equal (fx* 4 4950) (atomic-fxbox-ref pc-sum)))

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

;; Poison-free single-init fiber-once: validation, 16-fiber race executing
;; initializer strictly once, and poison-free rollback & retry when initial
;; attempts raise exceptions while sibling waiters are parked.
(let ((o (make-fiber-once)))
  (test-equal #t (fiber-once? o))
  (test-equal #f (fiber-once? 'not-once))
  (test-equal #f (fiber-once-done? o))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-done? 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-call! 'bad (lambda () 1)) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-once-call! o 'bad) #f))))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (init-runs (make-atomic-fxbox 0))
       (results (make-vector 16 #f))
       (retry-attempts (make-atomic-fxbox 0))
       (retry-errs (make-atomic-fxbox 0))
       (retry-ok (make-atomic-fxbox 0))
       (o1 (make-fiber-once))
       (o2 (make-fiber-once)))
  (run-fibers
   (lambda ()
     ;; 1. 16 competing fibers -> strictly 1 initializer run, all get 9001
     (with-nursery
      (lambda (n)
        (let lp ((i 0))
          (if (fx< i 16)
              (let ((idx i))
                (fiber-spawn
                 (lambda ()
                   (if (fx= (fxand idx 3) 0) (fiber-yield))
                   (vector-set! results idx
                     (fiber-once-call!
                      o1
                      (lambda ()
                        (fiber-sleep! 0.008)
                        (atomic-fxbox+/fetch! init-runs 1)
                        9001))))
                 n)
                (lp (fx+ i 1)))))))
     ;; 2. Poison-free retry: first 2 attempts fail, 3rd commits for all callers
     (with-nursery
      (lambda (n)
        (let lp ((i 0))
          (if (fx< i 8)
              (begin
                (fiber-spawn
                 (lambda ()
                   (with-exception-catcher
                    (lambda (e)
                      (if (eq? e 'init-transient-fail)
                          (atomic-fxbox+/fetch! retry-errs 1)))
                    (lambda ()
                      (let ((v (fiber-once-call!
                                o2
                                (lambda ()
                                  (let ((att (fx+ (atomic-fxbox+/fetch! retry-attempts 1) 1)))
                                    (fiber-yield)
                                    (if (fx<= att 2)
                                        (raise 'init-transient-fail)
                                        'recovered-ok))))))
                        (if (eq? v 'recovered-ok)
                            (atomic-fxbox+/fetch! retry-ok 1))))))
                 n)
                (lp (fx+ i 1))))))))
   workers: w)
  (test-equal #t (fiber-once-done? o1))
  (test-equal 1 (atomic-fxbox-ref init-runs))
  (let chk ((i 0) (bad 0))
    (if (fx= i 16)
        (test-equal 0 bad)
        (chk (fx+ i 1) (if (fx= (vector-ref results i) 9001) bad (fx+ bad 1)))))
  (test-equal #t (fiber-once-done? o2))
  (test-equal 2 (atomic-fxbox-ref retry-errs))
  (test-equal 6 (atomic-fxbox-ref retry-ok))
  (test-equal 'recovered-ok (fiber-once-call! o2 (lambda () 'should-not-run))))

;; Lock-free countdown fiber-latch: validation, pre-closed count=0, 16-worker
;; concurrent countdown with strictly 1 zero-crossing, extra count-down no-op,
;; 6-waiter broadcast, and fiber-select composition via fiber-latch-channel.
(let ((l0 (make-fiber-latch 0)))
  (test-equal #t (fiber-latch? l0))
  (test-equal #f (fiber-latch? 'not-latch))
  (test-equal 0 (fiber-latch-count l0))
  (test-equal #f (fiber-latch-count-down! l0))
  (test-equal #t (fiber-channel-closed? (fiber-latch-channel l0)))
  (fiber-latch-wait! l0)
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-latch -1) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-latch-count 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-latch-channel 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-latch-count-down! l0 -1) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-latch-wait! 'bad) #f))))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (latch (make-fiber-latch 16))
       (zero-crosses (make-atomic-fxbox 0))
       (waiters-woken (make-atomic-fxbox 0))
       (sel-latch-res #f))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        ;; 6 broadcast waiters + 1 fiber-select waiter
        (let wlp ((i 0))
          (if (fx< i 6)
              (begin
                (fiber-spawn
                 (lambda ()
                   (fiber-latch-wait! latch)
                   (if (fx= (fiber-latch-count latch) 0)
                       (atomic-fxbox+/fetch! waiters-woken 1)))
                 n)
                (wlp (fx+ i 1)))))
        (fiber-spawn
         (lambda ()
           (set! sel-latch-res
             (fiber-select
               (recv: (fiber-latch-channel latch) (_) 'latch-fired)
               (timeout: 2.0 'timed-out))))
         n)
        ;; 16 workers counting down concurrently
        (let clp ((i 0))
          (if (fx< i 16)
              (begin
                (fiber-spawn
                 (lambda ()
                   (if (fx= (fxand i 3) 0) (fiber-yield))
                   (if (fiber-latch-count-down! latch)
                       (atomic-fxbox+/fetch! zero-crosses 1)))
                 n)
                (clp (fx+ i 1))))))))
   workers: w)
  (test-equal 0 (fiber-latch-count latch))
  (test-equal #f (fiber-latch-count-down! latch))
  (test-equal 1 (atomic-fxbox-ref zero-crosses))
  (test-equal 6 (atomic-fxbox-ref waiters-woken))
  (test-equal 'latch-fired sel-latch-res))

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

;; Reactive state watch (fiber-watch): validation, modify!, latest-value
;; coalescing, pre-close unseen delivery before #!eof, timeout handling, and
;; 6 concurrent subscribers observing monotonic updates across P cores.
(let ((w (make-fiber-watch 'init)))
  (test-equal #t (fiber-watch? w))
  (test-equal #f (fiber-watch? 'not-watch))
  (test-equal 0 (fiber-watch-version w))
  (test-equal 'init (fiber-watch-ref w))
  (test-equal #f (fiber-watch-closed? w))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-ref 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-send! 'bad 1) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-modify! w 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-changed! 'bad) #f)))
  (let ((rx (fiber-watch-subscribe w)))
    (test-equal #t (fiber-watch-receiver? rx))
    (test-equal 'init (fiber-watch-borrow rx))
    (test-equal #f (fiber-watch-changed! rx 0))
    ;; Coalesce 2 updates + close -> subscriber sees final 'v2 BEFORE #!eof
    (fiber-watch-send! w 'v1)
    (test-equal 'v2 (fiber-watch-modify! w (lambda (cur) (if (eq? cur 'v1) 'v2 'bad))))
    (test-equal 2 (fiber-watch-version w))
    (fiber-watch-close! w)
    (test-equal #t (fiber-watch-closed? w))
    (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-send! w 'v3) #f)))
    (test-equal #t (fiber-watch-changed! rx))
    (test-equal 'v2 (fiber-watch-borrow rx))
    (test-equal #!eof (fiber-watch-changed! rx))))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (wt (make-fiber-watch 0))
       (sub-finals (make-vector 6 -1))
       (mono-errs (make-atomic-fxbox 0))
       (to-res 'unset)
       (t0 (real-time)))
  (run-fibers
   (lambda ()
     ;; Timeout returns #f cleanly
     (let ((rx-idle (fiber-watch-subscribe (make-fiber-watch 0))))
       (set! to-res (fiber-watch-changed! rx-idle 0.015)))
     ;; 6 concurrent subscribers observing producer updating 1..50 + close
     (with-nursery
      (lambda (n)
        (let slp ((id 0))
          (if (fx< id 6)
              (let ((idx id)
                    (rx (fiber-watch-subscribe wt)))
                (fiber-spawn
                 (lambda ()
                   (let lp ((prev 0))
                     (let ((r (fiber-watch-changed! rx 10.0)))
                       (cond
                         ((eof-object? r)
                          (vector-set! sub-finals idx prev))
                         (r
                          (let ((cur (fiber-watch-borrow rx)))
                            (if (fx<= cur prev)
                                (atomic-fxbox+/fetch! mono-errs 1))
                            (lp cur)))
                         (else
                          (atomic-fxbox+/fetch! mono-errs 1))))))
                 n)
                (slp (fx+ id 1)))))
        (fiber-spawn
         (lambda ()
           (let plp ((k 1))
             (if (fx<= k 50)
                 (begin
                   (fiber-watch-send! wt k)
                   (if (fx= (fxand k 3) 0) (fiber-yield))
                   (plp (fx+ k 1)))))
           (fiber-watch-close! wt))
         n))))
   workers: w)
  (test-equal #f to-res)
  (test-equal 0 (atomic-fxbox-ref mono-errs))
  (test-equal #t (< (- (real-time) t0) 0.5))
  (let chk ((i 0) (bad 0))
    (if (fx= i 6)
        (test-equal 0 bad)
        (chk (fx+ i 1) (if (fx= (vector-ref sub-finals i) 50) bad (fx+ bad 1))))))

;; Bounded multi-subscriber fiber-broadcast: validation, lag clamping & exact
;; cumulative lag accounting, pre-close retained drain before #!eof, timeout,
;; and 4 concurrent subscribers receiving 100 items each in exact FIFO order.
(let ((bc (make-fiber-broadcast 4)))
  (test-equal #t (fiber-broadcast? bc))
  (test-equal #f (fiber-broadcast? 'not-bc))
  (test-equal #f (fiber-broadcast-closed? bc))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (make-fiber-broadcast 0) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-send! 'bad 1) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-subscribe 'bad) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-recv! 'bad) #f)))
  ;; Slow subscriber lags behind cap=4 after 10 sends -> lagged=6, drains (6 7 8 9), then #!eof
  (let ((sub (fiber-broadcast-subscribe bc)))
    (test-equal #t (fiber-broadcast-receiver? sub))
    (test-equal 'empty (fiber-broadcast-try-recv! sub 'empty))
    (let slp ((k 0))
      (if (fx< k 10)
          (begin (fiber-broadcast-send! bc k) (slp (fx+ k 1)))))
    (fiber-broadcast-close! bc)
    (test-equal #t (fiber-broadcast-closed? bc))
    (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-send! bc 99) #f)))
    (let ((got (let dlp ((acc '()))
                 (let ((v (fiber-broadcast-try-recv! sub 'empty)))
                   (if (eof-object? v)
                       (reverse acc)
                       (dlp (cons v acc)))))))
      (test-equal '(6 7 8 9) got)
      (test-equal 6 (fiber-broadcast-lagged-count sub)))))

(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (bc (make-fiber-broadcast 128))
       (sub-sums (make-vector 4 0))
       (sub-cnts (make-vector 4 0))
       (sub-lags (make-vector 4 -1))
       (to-val 'unset))
  (run-fibers
   (lambda ()
     (let ((idle-sub (fiber-broadcast-subscribe (make-fiber-broadcast 4))))
       (set! to-val (fiber-broadcast-recv! idle-sub 0.015 'bc-timed-out)))
     (with-nursery
      (lambda (n)
        (let slp ((id 0))
          (if (fx< id 4)
              (let ((idx id)
                    (sub (fiber-broadcast-subscribe bc)))
                (fiber-spawn
                 (lambda ()
                   (let lp ((s 0) (c 0))
                     (let ((v (fiber-broadcast-recv! sub 10.0 'err-to)))
                       (if (eof-object? v)
                           (begin
                             (vector-set! sub-sums idx s)
                             (vector-set! sub-cnts idx c)
                             (vector-set! sub-lags idx (fiber-broadcast-lagged-count sub)))
                           (lp (fx+ s v) (fx+ c 1))))))
                 n)
                (slp (fx+ id 1)))))
        (fiber-spawn
         (lambda ()
           (let plp ((k 0))
             (if (fx< k 100)
                 (begin
                   (fiber-broadcast-send! bc k)
                   (if (fx= (fxand k 15) 0) (fiber-yield))
                   (plp (fx+ k 1)))))
           (fiber-broadcast-close! bc))
         n))))
   workers: w)
  (test-equal 'bc-timed-out to-val)
  (let chk ((i 0))
    (if (fx< i 4)
        (begin
          (test-equal 100 (vector-ref sub-cnts i))
          (test-equal 4950 (vector-ref sub-sums i))
          (test-equal 0 (vector-ref sub-lags i))
          (chk (fx+ i 1))))))

;;;============================================================================

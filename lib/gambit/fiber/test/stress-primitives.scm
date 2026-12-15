;;;============================================================================

;;; File: "stress-primitives.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; SMP Stress Tests for Broadcast, Watch, Unbounded, Pool, Task, Promise, & Timers

;; Lock-free seqlock multi-subscriber broadcast overwrite/lag/batch/EOF stress,
;; inline fiber-local zero-tc-alloc + default-prompt-tag boundary parity, and
;; top-level zero-with-finally cancel-scope + cached pctx spawn isolation.
(let ()
  ;; 1. Inline fiber-local preserves tc == #f on clean fiber and honors SRFI-226
  ;;    default-continuation-prompt-tag mark boundary while seeing through custom tags.
  (let ((k (make-fiber-local 'def-k))
        (custom-pt (make-continuation-prompt-tag 'fl-custom)))
    (run-fibers
     (lambda ()
       (let ((clean-tc (box 'unset))
             (custom-v (box #f))
             (default-v (box #f)))
         (with-nursery
          (lambda (n)
            (fiber-spawn
             (lambda ()
               (test-equal 'def-k (fiber-local-ref k))
               (test-equal #f (fiber-cancelled?))
               (set-box! clean-tc (gambit/fiber/context#%get-tc)))
             n)))
         (test-equal #f (unbox clean-tc))
         (with-fiber-local k 'outer-v
           (lambda ()
             (call-with-continuation-prompt
              (lambda () (set-box! custom-v (fiber-local-ref k)))
              custom-pt)
             (call-with-continuation-prompt
              (lambda () (set-box! default-v (fiber-local-ref k)))
              (default-continuation-prompt-tag))))
         (test-equal 'outer-v (unbox custom-v))
         (test-equal 'def-k (unbox default-v))))
     workers: 2))

  ;; 2. Top-level & nested with-fiber-cancel-scope multi-value return & cleanup
  (let ()
    (define (vals->list th) (call-with-values th list))
    (run-fibers
     (lambda ()
       (test-equal '(10 20)
         (vals->list (lambda () (with-fiber-cancel-scope (lambda (tok) (values 10 20))))))
       (let ((captured-par #f))
         (with-fiber-cancel-scope
          (lambda (par)
            (set! captured-par par)
            (test-equal 'nested-ok
              (with-fiber-cancel-scope
               (lambda (ch)
                 (test-equal #t (eq? (fiber-current-cancel-token) ch))
                 'nested-ok)))
            (test-equal #t (eq? (fiber-current-cancel-token) par))))
         (test-equal #f (fiber-current-cancel-token))))
     workers: 1))

  ;; 3. Lock-free seqlock broadcast SMP heavy overwrite + lag conservation + batch drain
  (let* ((bc (make-fiber-broadcast 4))
         (total 8000)
         (s-single1 (fiber-broadcast-subscribe bc))
         (s-single2 (fiber-broadcast-subscribe bc))
         (s-batch1  (fiber-broadcast-subscribe bc))
         (s-batch2  (fiber-broadcast-subscribe bc))
         (bad (make-atomic-fxbox 0))
         (done-sum (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       (with-nursery
        (lambda (n)
          (for-each
           (lambda (sub)
             (fiber-spawn
              (lambda ()
                (let loop ((prev -1) (cnt 0))
                  (let ((v (fiber-broadcast-recv! sub)))
                    (if (eof-object? v)
                        (begin
                          (if (not (fx= (fx+ cnt (fiber-broadcast-lagged-count sub)) total))
                              (atomic-fxbox+/fetch! bad 1))
                          (atomic-fxbox+/fetch! done-sum 1))
                        (begin
                          (if (or (not (pair? v))
                                  (not (fx= (car v) (cdr v)))
                                  (fx<= (car v) prev))
                              (atomic-fxbox+/fetch! bad 1))
                          (loop (car v) (fx+ cnt 1)))))))
              n))
           (list s-single1 s-single2))
          (for-each
           (lambda (sub)
             (fiber-spawn
              (lambda ()
                (let ((buf (make-vector 8 #f)))
                  (let loop ((prev -1) (cnt 0))
                    (let ((k (fiber-broadcast-recv-batch! sub buf 0 8)))
                      (if (eof-object? k)
                          (begin
                            (if (not (fx= (fx+ cnt (fiber-broadcast-lagged-count sub)) total))
                                (atomic-fxbox+/fetch! bad 1))
                            (atomic-fxbox+/fetch! done-sum 1))
                          (let check ((i 0) (p prev))
                            (if (fx< i k)
                                (let ((v (vector-ref buf i)))
                                  (if (or (not (pair? v))
                                          (not (fx= (car v) (cdr v)))
                                          (fx<= (car v) p))
                                      (atomic-fxbox+/fetch! bad 1))
                                  (check (fx+ i 1) (car v)))
                                (loop p (fx+ cnt k)))))))))
              n))
           (list s-batch1 s-batch2))
          (let sloop ((i 0))
            (when (fx< i total)
              (fiber-broadcast-send! bc (cons i i))
              (sloop (fx+ i 1))))
          (fiber-broadcast-close! bc))))
     workers: (max 2 (min 6 (##current-vm-processor-count))))
    (test-equal 0 (atomic-fxbox-ref bad))
    (test-equal 4 (atomic-fxbox-ref done-sum)))

  ;; --------------------------------------------------------------------------
  ;; 24. SMP fiber-watch zero-convoy Dekker waiter queue, timeout unlink &
  ;;     final-update-before-close drain stress
  ;; --------------------------------------------------------------------------
  (let* ((w (make-fiber-watch 0))
         (total 2000)
         (rxs (let lp ((k 0) (acc '()))
                (if (fx< k 6) (lp (fx+ k 1) (cons (fiber-watch-subscribe w) acc)) acc)))
         (rx-wf1 (fiber-watch-subscribe w))
         (rx-wf2 (fiber-watch-subscribe w))
         (bad (make-atomic-fxbox 0))
         (done (make-atomic-fxbox 0))
         (w-to (make-fiber-watch 'init))
         (rx-to (fiber-watch-subscribe w-to)))
    (run-fibers
     (lambda ()
       ;; Timeout & clean waiter unlink on idle watch
       (test-equal #f (fiber-watch-changed! rx-to 0.002))
       (test-equal 'to (fiber-watch-wait-for! rx-to (lambda (v) (eq? v 'never)) 0.002 'to))
       (fiber-watch-send! w-to 'done)
       (test-equal #t (fiber-watch-changed! rx-to 0.1))
       (test-equal 'done (fiber-watch-borrow rx-to))
       (with-nursery
        (lambda (n)
          (for-each
           (lambda (rx)
             (fiber-spawn
              (lambda ()
                (let loop ((prev 0))
                  (let ((r (fiber-watch-changed! rx)))
                    (cond
                      ((eof-object? r)
                       (if (not (fx= prev total))
                           (atomic-fxbox+/fetch! bad 1))
                       (atomic-fxbox+/fetch! done 1))
                      ((eq? r #t)
                       (let ((v (fiber-watch-borrow rx)))
                         (if (or (not (fixnum? v)) (fx<= v prev))
                             (atomic-fxbox+/fetch! bad 1))
                         (loop v)))
                      (else
                       (atomic-fxbox+/fetch! bad 1))))))
              n))
           rxs)
          (fiber-spawn
           (lambda ()
             (let ((v (fiber-watch-wait-for! rx-wf1 (lambda (x) (fx>= x total)))))
               (if (not (fx= v total)) (atomic-fxbox+/fetch! bad 1))
               (atomic-fxbox+/fetch! done 1)))
           n)
          (fiber-spawn
           (lambda ()
             (let ((v (fiber-watch-wait-for! rx-wf2 (lambda (x) (fx>= x (fx+ total 1))))))
               (if (not (eof-object? v)) (atomic-fxbox+/fetch! bad 1))
               (atomic-fxbox+/fetch! done 1)))
           n)
          (let sloop ((i 1))
            (when (fx<= i total)
              (if (fx= (fxand i 3) 0)
                  (fiber-watch-send-replace! w i)
                  (fiber-watch-send! w i))
              (sloop (fx+ i 1))))
          (fiber-watch-close! w))))
     workers: (max 2 (min 6 (##current-vm-processor-count))))
    (test-equal 0 (atomic-fxbox-ref bad))
    (test-equal 8 (atomic-fxbox-ref done)))

  ;; --------------------------------------------------------------------------
  ;; 25. SMP unbounded-channel wait-free admission vs concurrent close rollback
  ;; --------------------------------------------------------------------------
  (let ((bad (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       (let rloop ((round 0))
         (when (fx< round 20)
           (let ((ch (make-fiber-unbounded-channel))
                 (admitted (make-atomic-fxbox 0))
                 (recvd (make-atomic-fxbox 0)))
             (with-nursery
              (lambda (n)
                (let ploop ((p 0))
                  (when (fx< p 4)
                    (fiber-spawn
                     (lambda ()
                       (let sloop ((i 0))
                         (when (fx< i 200)
                           (if (fiber-unbounded-send! ch i)
                               (atomic-fxbox+/fetch! admitted 1))
                           (sloop (fx+ i 1)))))
                     n)
                    (ploop (fx+ p 1))))
                (fiber-spawn
                 (lambda ()
                   (let dloop ()
                     (let ((v (fiber-unbounded-recv! ch)))
                       (if (not (eof-object? v))
                           (begin
                             (atomic-fxbox+/fetch! recvd 1)
                             (dloop))))))
                 n)
                (fiber-yield)
                (fiber-unbounded-close! ch)))
             (if (or (not (fx= (atomic-fxbox-ref admitted) (atomic-fxbox-ref recvd)))
                     (not (fx= (fiber-unbounded-len ch) 0))
                     (not (eof-object? (fiber-unbounded-try-recv! ch 'nope))))
                 (atomic-fxbox+/fetch! bad 1)))
           (rloop (fx+ round 1)))))
     workers: (max 2 (min 6 (##current-vm-processor-count))))
    (test-equal 0 (atomic-fxbox-ref bad)))

  ;; --------------------------------------------------------------------------
  ;; 26. SMP fiber-pool packed-state close drain & sentinel error-tag isolation
  ;; --------------------------------------------------------------------------
  (let ((bad (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       ;; Sentinel error-tag isolation on pool & join-set
       (with-fiber-pool 2
         (lambda (pool)
           (let ((t1 (fiber-pool-submit! pool (lambda () #f)))
                 (t2 (fiber-pool-submit! pool (lambda () (cons 'err 7))))
                 (t3 (fiber-pool-submit! pool (lambda () (raise 'pool-boom)))))
             (test-equal #f (fiber-await t1))
             (test-equal '(err . 7) (fiber-await t2))
             (test-equal 'caught
                         (with-exception-catcher
                          (lambda (e) (if (eq? e 'pool-boom) 'caught 'wrong))
                          (lambda () (fiber-await t3)))))))
       (let ((js (make-fiber-join-set)))
         (fiber-join-set-spawn! js (lambda () (cons 'err 9)))
         (fiber-join-set-spawn! js (lambda () (raise 'js-boom)))
         (let ((got-val #f) (got-err #f))
           (let lp ((k 0))
             (when (fx< k 2)
               (with-exception-catcher
                (lambda (e) (if (eq? e 'js-boom) (set! got-err #t)))
                (lambda ()
                  (let ((v (fiber-join-set-join-next! js)))
                    (if (equal? v '(err . 9)) (set! got-val #t)))))
               (lp (fx+ k 1))))
           (test-equal #t got-val)
           (test-equal #t got-err)))
       ;; Concurrent submit! racing with fiber-pool-close!
       (let rloop ((round 0))
         (when (fx< round 10)
           (let ((pool (make-fiber-pool 4 8)))
             (with-nursery
              (lambda (n)
                (let sloop ((s 0))
                  (when (fx< s 4)
                    (fiber-spawn
                     (lambda ()
                       (let lp ((i 0))
                         (when (fx< i 50)
                           (with-exception-catcher
                            (lambda (e) #!void)
                            (lambda ()
                              (let ((t (fiber-pool-submit! pool (lambda () (fx+ i 1)))))
                                (if (not (fx= (fiber-await t) (fx+ i 1)))
                                    (atomic-fxbox+/fetch! bad 1)))))
                           (lp (fx+ i 1)))))
                     n)
                    (sloop (fx+ s 1))))
                (fiber-yield)
                (fiber-pool-close! pool)))
             (test-equal #t (fiber-pool-closed? pool)))
           (rloop (fx+ round 1)))))
     workers: (max 2 (min 6 (##current-vm-processor-count))))
    (test-equal 0 (atomic-fxbox-ref bad)))

  ;; --------------------------------------------------------------------------
  ;; 27. SMP generation-aware spin barrier + timed refund stress
  ;; --------------------------------------------------------------------------
  (let* ((parties 6)
         (rounds 200)
         (bar (make-fiber-barrier parties))
         (leaders (make-atomic-fxbox 0))
         (followers (make-atomic-fxbox 0))
         (bad (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       ;; Verify timed refund still conserves participants before SMP rounds
       (let ((b2 (make-fiber-barrier 2)))
         (test-equal 'to (fiber-barrier-wait-timeout! b2 0.002 'to))
         (test-equal 0 (fiber-barrier-generation b2)))
       (with-nursery
        (lambda (n)
          (let sp ((p 0))
            (when (fx< p parties)
              (fiber-spawn
               (lambda ()
                 (let lp ((r 0))
                   (when (fx< r rounds)
                     (let ((res (fiber-barrier-wait! bar)))
                       (cond
                         ((eq? res #t) (atomic-fxbox+/fetch! leaders 1))
                         ((eq? res #f) (atomic-fxbox+/fetch! followers 1))
                         (else (atomic-fxbox+/fetch! bad 1))))
                     (lp (fx+ r 1)))))
               n)
              (sp (fx+ p 1)))))))
     workers: (max 2 (min 8 (##current-vm-processor-count))))
    (test-equal 0 (atomic-fxbox-ref bad))
    (test-equal rounds (fiber-barrier-generation bar))
    (test-equal rounds (atomic-fxbox-ref leaders))
    (test-equal (fx* rounds (fx- parties 1)) (atomic-fxbox-ref followers)))

  ;; --------------------------------------------------------------------------
  ;; 28. SMP unboxed spinlock rate-limiter & TTAS mutex/rwlock contention stress
  ;; --------------------------------------------------------------------------
  (let* ((rl (make-fiber-rate-limiter 1000000.0 5000))
         (acquired (make-atomic-fxbox 0))
         (mtx (make-fiber-mutex))
         (m-cnt 0)
         (rw (make-fiber-rwlock))
         (rw-val 0)
         (bad (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       ;; Burst clamp & exact error check on req > burst
       (test-equal #t (<= (fiber-rate-limiter-available-tokens rl) 5000.0))
       (test-equal 'exceeded
                   (with-exception-catcher
                    (lambda (e) 'exceeded)
                    (lambda () (fiber-rate-limiter-try-acquire! rl 5001))))
       (with-nursery
        (lambda (n)
          ;; 6 workers hammering rate-limiter, mutex, and writer-fair rwlock
          (let sp ((k 0))
            (when (fx< k 6)
              (fiber-spawn
               (lambda ()
                 (let lp ((i 0))
                   (when (fx< i 400)
                     (if (fiber-rate-limiter-try-acquire! rl 1)
                         (atomic-fxbox+/fetch! acquired 1))
                     (fiber-mutex-lock! mtx)
                     (set! m-cnt (fx+ m-cnt 1))
                     (fiber-mutex-unlock! mtx)
                     (if (fx= (fxand i 7) 0)
                         (begin
                           (fiber-rwlock-write-lock! rw)
                           (set! rw-val (fx+ rw-val 1))
                           (fiber-rwlock-write-unlock! rw))
                         (begin
                           (fiber-rwlock-read-lock! rw)
                           (if (fx< rw-val 0) (atomic-fxbox+/fetch! bad 1))
                           (fiber-rwlock-read-unlock! rw)))
                     (lp (fx+ i 1)))))
               n)
              (sp (fx+ k 1)))))))
     workers: (max 2 (min 8 (##current-vm-processor-count))))
    (test-equal 0 (atomic-fxbox-ref bad))
    (test-equal #t (> (atomic-fxbox-ref acquired) 0))
    (test-equal 2400 m-cnt)
    (test-equal 300 rw-val))

  ;; --------------------------------------------------------------------------
  ;; 29. SMP 6-state fiber-task complete/abort/select/timeout stress
  ;; --------------------------------------------------------------------------
  (let ((bad (make-atomic-fxbox 0))
        (ok-cnt (make-atomic-fxbox 0))
        (abort-cnt (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       ;; Sentinel isolation: returning (cons 'ftask-err 1) must not raise
       (let ((t-ok (fiber-async (lambda () (cons 'ftask-err 1))))
             (t-err (fiber-async (lambda () (raise 'task-boom)))))
         (test-equal '(ftask-err . 1) (fiber-await t-ok))
         (test-equal #t (fiber-task-done? t-ok))
         (test-equal #f (fiber-task-aborted? t-ok))
         (test-equal 'caught
                     (with-exception-catcher
                      (lambda (e) (if (eq? e 'task-boom) 'caught 'wrong))
                      (lambda () (fiber-await t-err)))))
       ;; Fast-path & expiring fiber-timeout + with-fiber-cancel-timeout
       (test-equal 123 (fiber-timeout 1.0 (lambda () 123)))
       (test-equal 'to (fiber-timeout 0.002 (lambda () (fiber-sleep! 0.05) 99) 'to))
       (test-equal 77 (with-fiber-cancel-timeout 1.0 (lambda (tok) (if (fiber-cancel-token-cancelled? tok) 0 77))))
       ;; Concurrent complete vs abort vs await + fiber-select race
       (let rloop ((r 0))
         (when (fx< r 40)
           (let ((t (fiber-async (lambda () (fiber-yield) (fx+ r 10)))))
             (with-nursery
              (lambda (n)
                (fiber-spawn
                 (lambda ()
                   (if (fx= (fxand r 1) 0)
                       (fiber-task-abort! t 'race)))
                 n)
                (fiber-spawn
                 (lambda ()
                   (with-exception-catcher
                    (lambda (e)
                      (if (fiber-cancelled-exception? e)
                          (atomic-fxbox+/fetch! abort-cnt 1)
                          (atomic-fxbox+/fetch! bad 1)))
                    (lambda ()
                      (let ((v (fiber-select (recv: t (x) x))))
                        (if (fx= v (fx+ r 10))
                            (atomic-fxbox+/fetch! ok-cnt 1)
                            (atomic-fxbox+/fetch! bad 1))))))
                 n))))
           (rloop (fx+ r 1)))))
     workers: (max 2 (min 8 (##current-vm-processor-count))))
    (test-equal 0 (atomic-fxbox-ref bad))
    (test-equal 40 (fx+ (atomic-fxbox-ref ok-cnt) (atomic-fxbox-ref abort-cnt))))

  ;; --------------------------------------------------------------------------
  ;; 30. SMP waiter-bit fiber-latch, join-set ready-cnt, & spin oneshot stress
  ;; --------------------------------------------------------------------------
  (let ((bad (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       ;; Waiter-bit latch: 40 rounds of 6 workers counting down + waiter + select
       (let rloop ((r 0))
         (when (fx< r 40)
           (let ((lt (make-fiber-latch 6)))
             (with-nursery
              (lambda (n)
                (let sp ((k 0))
                  (when (fx< k 6)
                    (fiber-spawn (lambda () (fiber-latch-count-down! lt 1)) n)
                    (sp (fx+ k 1))))
                (fiber-latch-wait! lt)
                (if (not (fx= (fiber-latch-count lt) 0))
                    (atomic-fxbox+/fetch! bad 1))
                (if (not (eq? #t (fiber-select (recv: lt (v) v))))
                    (atomic-fxbox+/fetch! bad 1)))))
           (rloop (fx+ r 1))))
       ;; Join-set atomic ready-cnt + error sentinel + batch drain under SMP
       (let ((js (make-fiber-join-set)))
         (fiber-join-set-spawn-batch!
          js
          (list (lambda () 10)
                (lambda () 20)
                (lambda () (cons 'fjs-err 30))
                (lambda () (raise 'js-err-40))))
         (let ((sum 0) (got-pair #f) (got-err #f))
           (let lp ((k 0))
             (when (fx< k 4)
               (with-exception-catcher
                (lambda (e) (if (eq? e 'js-err-40) (set! got-err #t) (atomic-fxbox+/fetch! bad 1)))
                (lambda ()
                  (let ((v (fiber-join-set-join-next! js)))
                    (cond
                      ((fixnum? v) (set! sum (fx+ sum v)))
                      ((equal? v '(fjs-err . 30)) (set! got-pair #t))
                      (else (atomic-fxbox+/fetch! bad 1))))))
               (lp (fx+ k 1))))
           (test-equal 30 sum)
           (test-equal #t got-pair)
           (test-equal #t got-err)
           (test-equal #t (fiber-join-set-empty? js))
           (test-equal #!eof (fiber-join-set-join-next! js))))
       ;; Oneshot cross-worker spin-recv stress
       (let ((ch (make-fiber-channel 8)))
         (with-nursery
          (lambda (n)
            (fiber-spawn
             (lambda ()
               (let lp ((i 0))
                 (when (fx< i 200)
                   (let ((os (fiber-recv! ch)))
                     (fiber-oneshot-send! os (fx* i 3)))
                   (lp (fx+ i 1)))))
             n)
            (let lp ((i 0))
              (when (fx< i 200)
                (let ((os (make-fiber-oneshot)))
                  (fiber-send! ch os)
                  (if (not (fx= (fiber-oneshot-recv! os) (fx* i 3)))
                      (atomic-fxbox+/fetch! bad 1)))
                (lp (fx+ i 1))))))))
     workers: (max 2 (min 8 (##current-vm-processor-count))))
    (test-equal 0 (atomic-fxbox-ref bad)))

  ;; --------------------------------------------------------------------------
  ;; 31. SMP 5-state waiter-bit fiber-promise deliver/fail/await/select races
  ;; --------------------------------------------------------------------------
  (let ((bad (make-atomic-fxbox 0))
        (ok-wins (make-atomic-fxbox 0))
        (err-wins (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       ;; Uncontended lock-free deliver & fail fast paths
       (let ((p1 (make-fiber-promise))
             (p2 (make-fiber-promise)))
         (test-equal #f (fiber-promise-fulfilled? p1))
         (test-equal 'miss (fiber-promise-try-await p1 'miss))
         (test-equal #t (fiber-promise-deliver! p1 1234))
         (test-equal #f (fiber-promise-deliver! p1 9999))
         (test-equal #f (fiber-promise-fail! p1 'late-err))
         (test-equal #t (fiber-promise-fulfilled? p1))
         (test-equal 1234 (fiber-promise-await p1))
         (test-equal 1234 (fiber-promise-await-timeout p1 1.0 'to))
         (test-equal 1234 (fiber-select (recv: p1 (v) v)))
         (test-equal #t (fiber-promise-fail! p2 'boom))
         (test-equal #f (fiber-promise-deliver! p2 0))
         (test-equal #t (fiber-promise-fulfilled? p2))
         (let ((caught #f))
           (with-exception-catcher
            (lambda (e) (set! caught (eq? e 'boom)))
            (lambda () (fiber-promise-await p2)))
           (test-equal #t caught)))
       ;; 60 SMP rounds: concurrent deliver vs fail vs single-waiter await,
       ;; timed await, multi-waiter channel, and fiber-select registration
       (let rloop ((r 0))
         (when (fx< r 60)
           (let ((p (make-fiber-promise))
                 (winners (make-atomic-fxbox 0)))
             (with-nursery
              (lambda (n)
                (fiber-spawn
                 (lambda ()
                   (if (fx= (fxand r 1) 0) (fiber-yield))
                   (if (fiber-promise-deliver! p (fx+ r 100))
                       (begin
                         (atomic-fxbox+/fetch! winners 1)
                         (atomic-fxbox+/fetch! ok-wins 1))))
                 n)
                (fiber-spawn
                 (lambda ()
                   (if (fx= (fxand r 1) 1) (fiber-yield))
                   (if (fiber-promise-fail! p (cons 'perr r))
                       (begin
                         (atomic-fxbox+/fetch! winners 1)
                         (atomic-fxbox+/fetch! err-wins 1))))
                 n)
                (fiber-spawn
                 (lambda ()
                   (with-exception-catcher
                    (lambda (e)
                      (if (not (and (pair? e) (eq? (car e) 'perr) (fx= (cdr e) r)))
                          (atomic-fxbox+/fetch! bad 1)))
                    (lambda ()
                      (let ((v (fiber-promise-await-timeout p 5.0 'to)))
                        (if (not (fx= v (fx+ r 100)))
                            (atomic-fxbox+/fetch! bad 1))))))
                 n)
                (fiber-spawn
                 (lambda ()
                   (with-exception-catcher
                    (lambda (e)
                      (if (not (and (pair? e) (eq? (car e) 'perr) (fx= (cdr e) r)))
                          (atomic-fxbox+/fetch! bad 1)))
                    (lambda ()
                      (let ((v (fiber-select (recv: p (x) x) (timeout: 5.0 'to))))
                        (if (not (fx= v (fx+ r 100)))
                            (atomic-fxbox+/fetch! bad 1))))))
                 n)))
             (if (not (fx= (atomic-fxbox-ref winners) 1))
                 (atomic-fxbox+/fetch! bad 1)))
           (rloop (fx+ r 1)))))
     workers: (max 2 (min 8 (##current-vm-processor-count))))
    (test-equal 0 (atomic-fxbox-ref bad))
    (test-equal 60 (fx+ (atomic-fxbox-ref ok-wins) (atomic-fxbox-ref err-wins))))

  ;; --------------------------------------------------------------------------
  ;; 32. SMP 3-state waiter/child-bit fiber-cancel-token & timer grace-window
  ;; --------------------------------------------------------------------------
  (let ((bad (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       ;; Unwatched lock-free cancel + zero-second scoped cancel timeout
       (let ((t0 (make-fiber-cancel-token)))
         (test-equal #f (fiber-cancel-token-cancelled? t0))
         (fiber-cancel-token-cancel! t0)
         (test-equal #t (fiber-cancel-token-cancelled? t0))
         (fiber-cancel-token-cancel! t0)
         (test-equal #t (fiber-cancel-token-cancelled? t0))
         (let ((c-late (fiber-cancel-token-child t0)))
           (test-equal #t (fiber-cancel-token-cancelled? c-late))))
       (test-equal #t (with-fiber-cancel-timeout 0 (lambda (tok) (fiber-cancel-token-cancelled? tok))))
       ;; 60 SMP rounds: concurrent child-attach + select + timed-wait vs fast-cancel
       (let rloop ((r 0))
         (when (fx< r 60)
           (let ((parent (make-fiber-cancel-token))
                 (child-box (box #f)))
             (with-nursery
              (lambda (n)
                (fiber-spawn
                 (lambda ()
                   (if (fx= (fxand r 1) 0) (fiber-yield))
                   (fiber-cancel-token-cancel! parent))
                 n)
                (fiber-spawn
                 (lambda ()
                   (let ((c (fiber-cancel-token-child parent)))
                     (set-box! child-box c)
                     (if (not (eq? #t (fiber-cancel-token-wait! c 5.0 'to)))
                         (atomic-fxbox+/fetch! bad 1))))
                 n)
                (fiber-spawn
                 (lambda ()
                   (if (not (eq? #t (fiber-select (recv: parent (v) v) (timeout: 5.0 'to))))
                       (atomic-fxbox+/fetch! bad 1)))
                 n)))
             (if (not (fiber-cancel-token-cancelled? parent))
                 (atomic-fxbox+/fetch! bad 1))
             (let ((c (unbox child-box)))
               (if (or (not c) (not (fiber-cancel-token-cancelled? c)))
                   (atomic-fxbox+/fetch! bad 1))))
           (rloop (fx+ r 1))))
       ;; Timer grace-window hysteresis stress: burst of fast-cancelled long
       ;; timers interleaved with a genuinely short timer that must fire promptly
       (let ((ch (make-fiber-channel 1))
             (mtx (make-fiber-mutex))
             (sem (make-fiber-semaphore 1)))
         (let lp ((i 0))
           (when (fx< i 200)
             (fiber-send! ch i)
             (if (not (fx= i (fiber-recv-timeout! ch 1.0 'to)))
                 (atomic-fxbox+/fetch! bad 1))
             (fiber-mutex-lock-timeout! mtx 1.0)
             (fiber-mutex-unlock! mtx)
             (fiber-semaphore-acquire-timeout! sem 1.0)
             (fiber-semaphore-release! sem)
             (lp (fx+ i 1))))
         ;; Now arm a short 5ms timer while shard is in 5ms grace window
         (let ((t0 (real-time))
               (res (fiber-recv-timeout! ch 0.005 'timed-out)))
           (if (not (eq? res 'timed-out))
               (atomic-fxbox+/fetch! bad 1))
           (if (> (- (real-time) t0) 1.0)
               (atomic-fxbox+/fetch! bad 1)))
         ;; Wait >10ms so shard transitions to 0%-CPU idle, then verify fresh short timer fires
         (fiber-sleep! 0.012)
         (let ((t1 (real-time))
               (res2 (fiber-select (recv: ch (v) v) (timeout: 0.005 'sel-to))))
           (if (not (eq? res2 'sel-to))
               (atomic-fxbox+/fetch! bad 1))
           (if (> (- (real-time) t1) 1.0)
               (atomic-fxbox+/fetch! bad 1)))))
     workers: (max 2 (min 8 (##current-vm-processor-count))))
    (test-equal 0 (atomic-fxbox-ref bad))))

;;;============================================================================

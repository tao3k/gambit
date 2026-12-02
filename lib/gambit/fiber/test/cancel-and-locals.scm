;;;============================================================================

;;; File: "cancel-and-locals.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Tests for Graceful Semaphore Close & Permit Addition, Wait-Free Lock/Limiter
;;; Diagnostics, Inherited Fiber-Local Context, Implicit Cancellation Scopes,
;;; Interruptible Waits, and Preemptive Task Abort.

;; ---------------------------------------------------------------------------
;; 1. Graceful Semaphore Close & Permit Addition
;; ---------------------------------------------------------------------------

(run-fibers
  (lambda ()
    (let ((sem (make-fiber-semaphore 1)))
      (test-equal #f (fiber-semaphore-closed? sem))
      (test-equal (fiber-semaphore-available-permits sem) 1)
      (test-assert (fiber-semaphore-try-acquire! sem))
      (test-equal (fiber-semaphore-available-permits sem) 0)

      ;; Batch permit addition wakes multiple parked waiters
      (let ((woke (make-fiber-channel 4))
            (ready (make-fiber-channel 4)))
        (with-nursery
          (lambda (n)
            (let lp ((i 0))
              (if (< i 3)
                  (begin
                    (fiber-spawn
                      (lambda ()
                        (fiber-send! ready i)
                        (fiber-semaphore-acquire! sem)
                        (fiber-send! woke i))
                      n)
                    (lp (+ i 1)))))
            ;; Wait for all 3 fibers to start and yield so they park
            (fiber-recv! ready)
            (fiber-recv! ready)
            (fiber-recv! ready)
            (fiber-yield)
            (fiber-semaphore-add-permits! sem 3)
            (test-equal (length (list (fiber-recv! woke)
                                        (fiber-recv! woke)
                                        (fiber-recv! woke)))
                          3)))
        (test-equal (fiber-semaphore-available-permits sem) 0))

      ;; Graceful close wakes both untimed (raises) and timed (returns timeout-val)
      (let ((untimed-err #f)
            (timed-res 'unset)
            (timed-elapsed 99.0)
            (started (make-fiber-channel 4)))
        (with-nursery
          (lambda (n)
            (fiber-spawn
              (lambda ()
                (fiber-send! started 'u)
                (with-exception-catcher
                  (lambda (e) (set! untimed-err #t))
                  (lambda () (fiber-semaphore-acquire! sem))))
              n)
            (fiber-spawn
              (lambda ()
                (fiber-send! started 't)
                (let ((t0 (real-time)))
                  (set! timed-res (fiber-semaphore-acquire-timeout! sem 10.0 1 'closed-to))
                  (set! timed-elapsed (- (real-time) t0))))
              n)
            (fiber-recv! started)
            (fiber-recv! started)
            (fiber-sleep! 0.01)
            (fiber-semaphore-close! sem)))
        (test-assert (fiber-semaphore-closed? sem))
        (test-equal (fiber-semaphore-available-permits sem) 0)
        (test-assert untimed-err)
        (test-equal timed-res 'closed-to)
        (test-assert (< timed-elapsed 2.0)))

      ;; Post-close invariants: try-acquire #f, acquire raises, release/add-permits no-op
      (test-equal #f (fiber-semaphore-try-acquire! sem))
      (test-equal (fiber-semaphore-acquire-timeout! sem 5.0 1 'already-closed) 'already-closed)
      (let ((raised? #f))
        (with-exception-catcher
          (lambda (e) (set! raised? #t))
          (lambda () (fiber-semaphore-acquire! sem)))
        (test-assert raised?))
      (fiber-semaphore-release! sem)
      (fiber-semaphore-add-permits! sem 5)
      (test-assert (fiber-semaphore-closed? sem))
      (test-equal (fiber-semaphore-available-permits sem) 0)))
  workers: 1)

;; Multi-worker semaphore close under contention (zero orphaned waiters)
(for-each
  (lambda (w)
    (run-fibers
      (lambda ()
        (let ((sem (make-fiber-semaphore 0))
              (done (make-fiber-channel 32))
              (started (make-fiber-channel 32)))
          (with-nursery
            (lambda (n)
              (let lp ((i 0))
                (if (< i 16)
                    (begin
                      (fiber-spawn
                        (lambda ()
                          (fiber-send! started i)
                          (if (even? i)
                              (with-exception-catcher
                                (lambda (e) (fiber-send! done 'err))
                                (lambda ()
                                  (fiber-semaphore-acquire! sem)
                                  (fiber-send! done 'ok)))
                              (fiber-send!
                                done
                                (fiber-semaphore-acquire-timeout! sem 10.0 1 'to))))
                        n)
                      (lp (+ i 1)))))
              (let lp ((i 0))
                (if (< i 16) (begin (fiber-recv! started) (lp (+ i 1)))))
              (fiber-sleep! 0.01)
              (fiber-semaphore-close! sem)))
          (let ((errs 0) (tos 0))
            (let lp ((i 0))
              (if (< i 16)
                  (let ((v (fiber-recv! done)))
                    (if (eq? v 'err) (set! errs (+ errs 1)))
                    (if (eq? v 'to) (set! tos (+ tos 1)))
                    (lp (+ i 1)))))
            (test-equal errs 8)
            (test-equal tos 8))))
      workers: w))
  '(1 4))

;; with-fiber-semaphore safely releases even if closed while held
(run-fibers
  (lambda ()
    (let ((sem (make-fiber-semaphore 1)))
      (test-equal
        (with-fiber-semaphore sem
          (lambda ()
            (fiber-semaphore-close! sem)
            42))
        42)
      (test-assert (fiber-semaphore-closed? sem))
      (test-equal (fiber-semaphore-available-permits sem) 0)))
  workers: 2)

;; ---------------------------------------------------------------------------
;; 2. Wait-Free Lock & Rate-Limiter Diagnostics
;; ---------------------------------------------------------------------------

(run-fibers
  (lambda ()
    (let ((mtx (make-fiber-mutex)))
      (test-equal #f (fiber-mutex-locked? mtx))
      (with-fiber-mutex mtx
        (lambda ()
          (test-assert (fiber-mutex-locked? mtx))))
      (test-equal #f (fiber-mutex-locked? mtx)))

    (let ((rw (make-fiber-rwlock)))
      (test-equal (fiber-rwlock-reader-count rw) 0)
      (test-equal #f (fiber-rwlock-write-locked? rw))
      (fiber-rwlock-read-lock! rw)
      (fiber-rwlock-read-lock! rw)
      (test-equal (fiber-rwlock-reader-count rw) 2)
      (test-equal #f (fiber-rwlock-write-locked? rw))
      (fiber-rwlock-read-unlock! rw)
      (test-equal (fiber-rwlock-reader-count rw) 1)
      (fiber-rwlock-read-unlock! rw)
      (test-equal (fiber-rwlock-reader-count rw) 0)
      (with-fiber-write-lock rw
        (lambda ()
          (test-assert (fiber-rwlock-write-locked? rw))
          (test-equal (fiber-rwlock-reader-count rw) 0)))
      (test-equal #f (fiber-rwlock-write-locked? rw)))

    (let ((rl (make-fiber-rate-limiter 100.0 5)))
      (let ((t0 (fiber-rate-limiter-available-tokens rl)))
        (test-assert (and (>= t0 4.5) (<= t0 5.0))))
      (test-assert (fiber-rate-limiter-try-acquire! rl 3))
      (let ((t1 (fiber-rate-limiter-available-tokens rl)))
        (test-assert (and (>= t1 1.5) (<= t1 5.0))))))
  workers: 2)

;; ---------------------------------------------------------------------------
;; 3. Inherited Fiber-Local Structured Context
;; ---------------------------------------------------------------------------

(run-fibers
  (lambda ()
    (let ((k-req (make-fiber-local 'anon))
          (k-nil (make-fiber-local)))
      (test-assert (fiber-local? k-req))
      (test-equal #f (fiber-local? 'not-a-local))
      (test-equal (fiber-local-ref k-req) 'anon)
      (test-equal (fiber-local-ref k-req 'override) 'override)
      (test-equal #f (fiber-local-ref k-nil))

      ;; Lexical shadowing & restore on normal + exception exit
      (test-equal
        (with-fiber-local k-req 'outer
          (lambda ()
            (let ((a (fiber-local-ref k-req))
                  (b (with-fiber-local k-req 'inner
                       (lambda () (fiber-local-ref k-req))))
                  (c (fiber-local-ref k-req)))
              (list a b c))))
        '(outer inner outer))
      (test-equal (fiber-local-ref k-req) 'anon)

      (with-exception-catcher
        (lambda (e) #t)
        (lambda ()
          (with-fiber-local k-req 'boom
            (lambda ()
              (test-equal (fiber-local-ref k-req) 'boom)
              (raise 'err)))))
      (test-equal (fiber-local-ref k-req) 'anon)

      ;; Inheritance across fiber-spawn, fiber-async, fiber-join-all, fiber-join-set
      (with-fiber-local k-req 'trace-42
        (lambda ()
          (let ((t (fiber-async
                     (lambda ()
                       (fiber-yield)
                       (let ((t2 (fiber-async
                                   (lambda ()
                                     (fiber-sleep! 0.002)
                                     (fiber-local-ref k-req)))))
                         (list (fiber-local-ref k-req) (fiber-await t2)))))))
            (test-equal (fiber-await t) '(trace-42 trace-42)))

          (test-equal
            (fiber-join-all
              (list (lambda () (fiber-yield) (fiber-local-ref k-req))
                    (lambda ()
                      (with-fiber-local k-req 'shadowed
                        (lambda () (fiber-yield) (fiber-local-ref k-req))))))
            '(trace-42 shadowed))

          (with-fiber-join-set
            (lambda (js)
              (fiber-join-set-spawn! js (lambda () (fiber-local-ref k-req)))
              (test-equal (fiber-join-set-join-next! js) 'trace-42)))

          ;; Sibling shadow isolation under 4-worker SMP contention
          (let ((ch (make-fiber-channel 32)))
            (with-nursery
              (lambda (n)
                (let lp ((i 0))
                  (if (< i 16)
                      (begin
                        (fiber-spawn
                          (lambda ()
                            (let ((inherited (fiber-local-ref k-req)))
                              (with-fiber-local k-req i
                                (lambda ()
                                  (fiber-yield)
                                  (fiber-sleep! 0.002)
                                  (fiber-yield)
                                  (fiber-send! ch (list inherited (fiber-local-ref k-req) i))))))
                          n)
                        (lp (+ i 1)))))))
            (let lp ((i 0))
              (if (< i 16)
                  (let ((row (fiber-recv! ch)))
                    (test-equal (car row) 'trace-42)
                    (test-equal (cadr row) (caddr row))
                    (lp (+ i 1))))))
          (test-equal (fiber-local-ref k-req) 'trace-42)))))
  workers: 4)

;; ---------------------------------------------------------------------------
;; 4. Implicit Cancellation Scopes & Interruptible Waits
;; ---------------------------------------------------------------------------

(run-fibers
  (lambda ()
    (test-equal #f (fiber-current-cancel-token))
    (test-equal #f (fiber-cancelled?))
    (fiber-check-cancelled!) ;; no-op outside scope

    ;; Nested scope propagation: parent -> child (not child -> parent)
    (with-fiber-cancel-scope
      (lambda (parent-tok)
        (test-assert (eq? (fiber-current-cancel-token) parent-tok))
        (test-equal #f (fiber-cancelled?))
        (with-fiber-cancel-scope
          (lambda (child-tok)
            (test-assert (eq? (fiber-current-cancel-token) child-tok))
            (fiber-cancel-token-cancel! child-tok)
            (test-assert (fiber-cancelled?))
            (let ((caught #f))
              (with-exception-catcher
                (lambda (e)
                  (test-assert (fiber-cancelled-exception? e))
                  (set! caught (fiber-cancelled-exception-reason e)))
                (lambda () (fiber-check-cancelled! 'child-stop)))
              (test-equal caught 'child-stop))))
        ;; Parent unaffected by child cancel
        (test-equal #f (fiber-cancelled?))

        ;; Normal fiber-sleep-cancelable! returns #t
        (test-assert (fiber-sleep-cancelable! 0.005))

        ;; Interruptible sleep wakes immediately on parent cancel
        (let ((sleep-res 'unset)
              (elapsed 99.0)
              (started (make-fiber-channel 1)))
          (with-nursery
            (lambda (n)
              (fiber-spawn
                (lambda ()
                  (fiber-send! started #t)
                  (let ((t0 (real-time)))
                    (set! sleep-res (fiber-sleep-cancelable! 10.0))
                    (set! elapsed (- (real-time) t0))))
                n)
              (fiber-recv! started)
              (fiber-sleep! 0.01)
              (fiber-cancel-token-cancel! parent-tok)))
          (test-equal #f sleep-res)
          (test-assert (< elapsed 2.0))
          (test-assert (fiber-cancelled?)))))

    ;; fiber-await-cancelable: normal completion & immediate cancel interruption
    (let ((fast (fiber-async (lambda () (+ 20 22)))))
      (test-equal (fiber-await-cancelable fast) 42))

    (with-fiber-cancel-scope
      (lambda (tok)
        (let* ((gate (make-fiber-channel 1))
               (slow (fiber-async (lambda () (fiber-recv! gate))))
               (caught-cancel #f)
               (elapsed 99.0))
          (fiber-spawn
            (lambda ()
              (fiber-sleep! 0.01)
              (fiber-cancel-token-cancel! tok)))
          (let ((t0 (real-time)))
            (with-exception-catcher
              (lambda (e)
                (set! caught-cancel (fiber-cancelled-exception? e)))
              (lambda ()
                (fiber-await-cancelable slow)))
            (set! elapsed (- (real-time) t0)))
          (test-assert caught-cancel)
          (test-assert (< elapsed 2.0))
          (fiber-send! gate 'done)
          (test-equal (fiber-await slow) 'done)))))
  workers: 4)

;; ---------------------------------------------------------------------------
;; 5. Preemptive Task Abort & Cancelable Async Tasks
;; ---------------------------------------------------------------------------

(run-fibers
  (lambda ()
    ;; Aborting a running task wakes fiber-await, fiber-await-timeout, and fiber-select
    (let* ((gate (make-fiber-channel 1))
           (task (fiber-async (lambda () (fiber-recv! gate) 'late-result)))
           (tok (fiber-task-cancel-token task))
           (res-await #f)
           (res-to #f)
           (res-sel #f)
           (ready (make-fiber-channel 4)))
      (test-equal #f (fiber-task-aborted? task))
      (test-equal #f (fiber-cancel-token-cancelled? tok))
      (with-nursery
        (lambda (n)
          (fiber-spawn
            (lambda ()
              (fiber-send! ready 1)
              (with-exception-catcher
                (lambda (e) (set! res-await e))
                (lambda () (fiber-await task))))
            n)
          (fiber-spawn
            (lambda ()
              (fiber-send! ready 2)
              (with-exception-catcher
                (lambda (e) (set! res-to e))
                (lambda () (fiber-await-timeout task 10.0 'to))))
            n)
          (fiber-spawn
            (lambda ()
              (fiber-send! ready 3)
              (with-exception-catcher
                (lambda (e) (set! res-sel e))
                (lambda ()
                  (fiber-select
                    (recv: task (v) v)
                    (timeout: 10.0 'sel-to)))))
            n)
          (fiber-recv! ready)
          (fiber-recv! ready)
          (fiber-recv! ready)
          (fiber-sleep! 0.01)
          (test-assert (fiber-task-abort! task 'user-stop))
          (test-equal #f (fiber-task-abort! task 'second-stop))))
      (test-assert (fiber-task-done? task))
      (test-assert (fiber-task-aborted? task))
      (test-assert (fiber-cancel-token-cancelled? tok))
      (test-assert (fiber-cancelled-exception? res-await))
      (test-equal (fiber-cancelled-exception-reason res-await) 'user-stop)
      (test-assert (fiber-cancelled-exception? res-to))
      (test-assert (fiber-cancelled-exception? res-sel))
      ;; Completing underlying fiber after abort never overwrites ABORTED state
      (fiber-send! gate 'go)
      (fiber-sleep! 0.01)
      (test-assert (fiber-task-aborted? task))
      (let ((caught #f))
        (with-exception-catcher
          (lambda (e) (set! caught (fiber-cancelled-exception? e)))
          (lambda () (fiber-try-await task)))
        (test-assert caught)))

    ;; Aborting an already-completed task returns #f and preserves its value
    (let ((done-task (fiber-async (lambda () 'finished))))
      (test-equal (fiber-await done-task) 'finished)
      (test-equal #f (fiber-task-abort! done-task))
      (test-equal #f (fiber-task-aborted? done-task))
      (test-equal (fiber-await done-task) 'finished))

    ;; Lazy cancel-token requested AFTER abort is already cancelled
    (let* ((g (make-fiber-channel 1))
           (t (fiber-async (lambda () (fiber-recv! g)))))
      (test-assert (fiber-task-abort! t 'early))
      (test-assert (fiber-cancel-token-cancelled? (fiber-task-cancel-token t)))
      (fiber-send! g 'release))

    ;; fiber-async-cancelable: abort immediately cancels internal sleep & runs with-finally
    (let ((cleaned (make-fiber-channel 1))
          (started (make-fiber-channel 1)))
      (let ((task (fiber-async-cancelable
                    (lambda (tok)
                      (with-finally
                        (lambda ()
                          (fiber-send! started (eq? tok (fiber-current-cancel-token)))
                          (fiber-sleep-cancelable! 10.0)
                          (fiber-check-cancelled! 'stopped))
                        (lambda ()
                          (fiber-send! cleaned 'cleaned-up)))))))
        (test-assert (fiber-recv! started))
        (let ((t0 (real-time)))
          (test-assert (fiber-task-abort! task 'abort-now))
          (test-equal (fiber-recv! cleaned) 'cleaned-up)
          (test-assert (< (- (real-time) t0) 2.0)))))

    ;; Enclosing cancel scope automatically cancels fiber-async-cancelable child
    (with-fiber-cancel-scope
      (lambda (scope-tok)
        (let ((started (make-fiber-channel 1))
              (woke-reason (make-fiber-channel 1)))
          (let ((task (fiber-async-cancelable
                        (lambda (tok)
                          (fiber-send! started #t)
                          (let ((ok? (fiber-sleep-cancelable! 10.0)))
                            (fiber-send! woke-reason ok?)
                            'exited-cleanly)))))
            (fiber-recv! started)
            (fiber-cancel-token-cancel! scope-tok)
            (test-equal #f (fiber-recv! woke-reason))
            (test-equal (fiber-await task) 'exited-cleanly)))))

    ;; 4-worker adversarial abort-vs-complete race (64 tasks)
    (let ((ok-cnt 0)
          (abort-cnt 0))
      (with-nursery
        (lambda (n)
          (let lp ((i 0))
            (if (< i 64)
                (begin
                  (let ((task (fiber-async
                                (lambda ()
                                  (if (even? i) (fiber-yield))
                                  (* i 3)))))
                    (fiber-spawn
                      (lambda ()
                        (if (odd? i) (fiber-yield))
                        (fiber-task-abort! task 'race))
                      n)
                    (with-exception-catcher
                      (lambda (e)
                        (test-assert (fiber-cancelled-exception? e))
                        (test-assert (fiber-task-aborted? task))
                        (set! abort-cnt (+ abort-cnt 1)))
                      (lambda ()
                        (let ((v (fiber-await task)))
                          (test-equal v (* i 3))
                          (test-equal #f (fiber-task-aborted? task))
                          (set! ok-cnt (+ ok-cnt 1))))))
                  (lp (+ i 1)))))))
      (test-equal (+ ok-cnt abort-cnt) 64)))
  workers: 4)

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
    (test-equal 4 (atomic-fxbox-ref done-sum))))

;;;============================================================================

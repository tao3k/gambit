;; 14k. Post-serial-phase steal-cascade wakeup regression:
;;      All W-1 peer carriers genuinely park in OS futex/ulock during a 30ms
;;      serial pause, then 1 worker bursts W*8 CPU-bound tasks into its local
;;      deque. Verifies steal-cascade wakes peers instead of stalling at 2/W.
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (n-tasks (fx* w 8))
       (seen (let ((v (make-vector w #f)))
               (let loop ((i 0))
                 (if (fx< i w)
                     (begin (vector-set! v i (make-atomic-fxbox 0))
                            (loop (fx+ i 1)))))
               v))
       (done (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     ;; Let peer carriers spin out and park in OS futex/ulock
     (thread-sleep! 0.03)
     (with-nursery
      (lambda (n)
        (let loop ((i 0))
          (if (fx< i n-tasks)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let ((wid (fiber-carrier-wid)))
                     (if (and wid (fx>= wid 0) (fx< wid w))
                         (atomic-fxbox-set! (vector-ref seen wid) 1)))
                   ;; Brief CPU burn so steals fan out across all woken carriers
                   (let spin ((k 0) (acc 0))
                     (if (fx< k 60000)
                         (spin (fx+ k 1) (fx+ acc (fxand k 7)))
                         (if (fx>= acc 0)
                             (atomic-fxbox+/fetch! done 1)))))
                 n)
                (loop (fx+ i 1))))))))
   workers: w)
  (test-equal n-tasks (atomic-fxbox-ref done))
  (let ((awake-wids
         (let loop ((i 0) (c 0))
           (if (fx< i w)
               (loop (fx+ i 1)
                     (fx+ c (atomic-fxbox-ref (vector-ref seen i))))
               c))))
    ;; On p>=4, steal cascade MUST wake >2 carriers (proving no 2/W stall!)
    (if (fx>= p 4)
        (test-assert (fx>= awake-wids (min w 3)))
        (test-assert (fx>= awake-wids 1)))))

;; 14l. Global-queue overflow cascade wakeup regression after serial park:
;;      Channel-woken burst lands in global-q while peers are parked; verifies
;;      global-pop cascade wakes parked peers and completes 100% of tasks.
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (n-waiters (fx* w 6))
       (done (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (let ((ch (make-fiber-channel n-waiters)))
       (with-nursery
        (lambda (n)
          (let loop ((i 0))
            (if (fx< i n-waiters)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((v (fiber-recv! ch)))
                       (let spin ((k 0) (acc v))
                         (if (fx< k 15000)
                             (spin (fx+ k 1) (fx+ acc 1))
                             (if (fx>= acc 0)
                                 (atomic-fxbox+/fetch! done 1))))))
                   n)
                  (loop (fx+ i 1)))))
          ;; Wait for all waiters to block and peer carriers to park
          (thread-sleep! 0.03)
          ;; Unblock all waiters in one burst (queues wakeups into global/local)
          (let sloop ((i 0))
            (if (fx< i n-waiters)
                (begin (fiber-send! ch i) (sloop (fx+ i 1)))))))))
   workers: w)
  (test-equal n-waiters (atomic-fxbox-ref done)))

;; 14m. Lock-free per-carrier TLS (fiber-carrier-tls / fiber-carrier-tls-set!):
;;      Verifies #f outside run-fibers, strict per-carrier ownership isolation
;;      across thousands of cross-carrier fiber yields, and 0 cross-carrier clobber.
(test-equal #f (fiber-carrier-tls))
(test-equal #f (fiber-carrier-wid))
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (n-fibers (fx* w 32))
       (ok-reads (make-atomic-fxbox 0))
       (bad-reads (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        (let loop ((i 0))
          (if (fx< i n-fibers)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let step ((j 0))
                     (if (fx< j 40)
                         (let* ((wid (fiber-carrier-wid))
                                (cur (fiber-carrier-tls)))
                           (if (not cur)
                               (let ((slot (cons wid (make-vector 4 wid))))
                                 (fiber-carrier-tls-set! slot)
                                 (set! cur slot)))
                           (if (and (pair? cur)
                                    (fx= (car cur) wid)
                                    (fx= (vector-ref (cdr cur) 3) wid))
                               (atomic-fxbox+/fetch! ok-reads 1)
                               (atomic-fxbox+/fetch! bad-reads 1))
                           (fiber-yield)
                           (step (fx+ j 1))))))
                 n)
                (loop (fx+ i 1))))))))
   workers: w)
  (test-equal (fx* n-fibers 40) (atomic-fxbox-ref ok-reads))
  (test-equal 0 (atomic-fxbox-ref bad-reads))
  (test-equal #f (fiber-carrier-tls)))

;; 14n. Adaptive-P multi-fiber allocation churn + explicit GC packed-ulock
;;      STW barrier & active young-nursery contraction regression.
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (n-fibers (fx* w 16))
       (done (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        (let loop ((i 0))
          (if (fx< i n-fibers)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let iter ((k 0) (acc 0))
                     (if (fx< k 120)
                         (let ((v (make-vector 256 k)))
                           (if (and (fx= i 0) (fx= (fxand k 15) 15)) (##gc))
                           (if (fx= (fxand k 7) 7) (fiber-yield))
                           (iter (fx+ k 1) (fx+ acc (vector-ref v 0) (vector-ref v 255))))
                         (if (fx= acc (fx* 120 119))
                             (atomic-fxbox+/fetch! done 1)))))
                 n)
                (loop (fx+ i 1))))))))
   workers: w)
  (##gc)
  (test-equal n-fibers (atomic-fxbox-ref done)))

;;;============================================================================
;;; Detached-Fiber Fault Isolation, Cleanup & Multi-Worker Quiescence

;; Uncaught exceptions in detached fibers must unwind dynamic-wind / with-finally
;; cleanups, clear carrier control state, keep all carrier OS worker threads alive,
;; and allow run-fibers to quiesce and return cleanly without deadlocking.
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (n-fault (max 8 (* 2 w)))
       (n-ok (max 8 (* 2 w)))
       (finally-cnt (make-atomic-fxbox 0))
       (dw-after-cnt (make-atomic-fxbox 0))
       (ok-cnt (make-atomic-fxbox 0))
       (mark-leaks (make-atomic-fxbox 0)))
  (let ((res
         (run-fibers
          (lambda ()
            (let loop ((i 0))
              (if (fx< i n-fault)
                  (begin
                    (fiber-spawn
                     (lambda ()
                       (with-continuation-mark 'detached-leak 'dirty
                         (with-finally
                          (lambda ()
                            (dynamic-wind
                              (lambda () #!void)
                              (lambda ()
                                (fiber-yield)
                                (error "detached-fault" i))
                              (lambda ()
                                (atomic-fxbox+/fetch! dw-after-cnt 1))))
                          (lambda ()
                            (atomic-fxbox+/fetch! finally-cnt 1))))))
                    (loop (fx+ i 1)))))
            (let loop2 ((i 0))
              (if (fx< i n-ok)
                  (begin
                    (fiber-spawn
                     (lambda ()
                       (fiber-yield)
                       (if (continuation-mark-set-first #f 'detached-leak #f)
                           (atomic-fxbox+/fetch! mark-leaks 1))
                       (atomic-fxbox+/fetch! ok-cnt 1)))
                    (loop2 (fx+ i 1)))))
            'root-survived)
          workers: w)))
    (test-equal 'root-survived res)
    (test-equal n-fault (atomic-fxbox-ref finally-cnt))
    (test-equal n-fault (atomic-fxbox-ref dw-after-cnt))
    (test-equal n-ok (atomic-fxbox-ref ok-cnt))
    (test-equal 0 (atomic-fxbox-ref mark-leaks))))

;;;============================================================================
;;; Cross-Scheduler Multi-Peer Fast-Slot Contention, Unbuffered Try-Ops &
;;; Closed-Nursery Lifecycle Guard

;; Multi-peer cross-scheduler contention on cap=1 and cap=2 channels exercises
;; concurrent rx-fast / tx-fast exchange-cancel routing across distinct
;; run-fibers schedulers with concurrent GC and verifies exact conservation.
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 6 (fxmax 2 (fxquotient p 2)))))
       (per-peer 200))
  (for-each
   (lambda (cap)
     (let ((ch (make-fiber-channel cap))
           (sum-sent (make-atomic-fxbox 0))
           (sum-recv (make-atomic-fxbox 0)))
       (let ((tA (thread-start!
                  (make-thread
                   (lambda ()
                     (run-fibers
                      (lambda ()
                        (with-nursery
                         (lambda (n)
                           (let loop ((i 0))
                             (if (fx< i 3)
                                 (begin
                                   (fiber-spawn
                                    (lambda ()
                                      (let lp ((k 0))
                                        (if (fx< k per-peer)
                                            (let ((v (fx+ (fx* i 1000) k)))
                                              (fiber-send! ch v)
                                              (atomic-fxbox+/fetch! sum-sent v)
                                              (if (and (fx= i 0) (fx= (fxand k 63) 63)) (##gc))
                                              (lp (fx+ k 1))))))
                                    n)
                                   (fiber-spawn
                                    (lambda ()
                                      (let lp ((k 0))
                                        (if (fx< k per-peer)
                                            (begin
                                              (atomic-fxbox+/fetch! sum-recv (fiber-recv! ch))
                                              (lp (fx+ k 1))))))
                                    n)
                                   (loop (fx+ i 1))))))))
                      workers: w)))))
             (tB (thread-start!
                  (make-thread
                   (lambda ()
                     (run-fibers
                      (lambda ()
                        (with-nursery
                         (lambda (n)
                           (let loop ((i 0))
                             (if (fx< i 3)
                                 (begin
                                   (fiber-spawn
                                    (lambda ()
                                      (let lp ((k 0))
                                        (if (fx< k per-peer)
                                            (let ((v (fx+ 5000 (fx* i 1000) k)))
                                              (fiber-send! ch v)
                                              (atomic-fxbox+/fetch! sum-sent v)
                                              (lp (fx+ k 1))))))
                                    n)
                                   (fiber-spawn
                                    (lambda ()
                                      (let lp ((k 0))
                                        (if (fx< k per-peer)
                                            (begin
                                              (atomic-fxbox+/fetch! sum-recv (fiber-recv! ch))
                                              (lp (fx+ k 1))))))
                                    n)
                                   (loop (fx+ i 1))))))))
                      workers: w))))))
         (thread-join! tA)
         (thread-join! tB)
         (test-equal (atomic-fxbox-ref sum-sent) (atomic-fxbox-ref sum-recv)))))
   '(1 2)))

;; Unbuffered (cap=0) fiber-try-send! / fiber-try-recv! linearizability:
;; observes parked peers reliably under lock synchronization and reports #!eof
;; after close without spurious misses.
(let ((ch-rx (make-fiber-channel 0))
      (ch-tx (make-fiber-channel 0))
      (got-tx #f)
      (got-rx #f))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        (fiber-spawn (lambda () (set! got-rx (fiber-recv! ch-rx))) n)
        (fiber-spawn (lambda () (set! got-tx (fiber-send! ch-tx 'unbuf-payload))) n)
        ;; Wait until both peers are parked, then rendezvous via try-ops
        (let loop ((tries 0))
          (if (not (fiber-try-send! ch-rx 'ping-unbuf))
              (begin (fiber-yield) (loop (fx+ tries 1)))))
        (let loop ((tries 0))
          (let ((v (fiber-try-recv! ch-tx 'none)))
            (if (eq? v 'none)
                (begin (fiber-yield) (loop (fx+ tries 1)))
                (test-equal 'unbuf-payload v)))))))
   workers: (max 2 (min 4 (##current-vm-processor-count))))
  (test-equal 'ping-unbuf got-rx)
  (test-equal #t got-tx)
  (fiber-channel-close! ch-rx)
  (test-equal #!eof (fiber-try-recv! ch-rx 'none))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-try-send! ch-rx 1) #f))))

;; Closed-nursery lifecycle guard: spawning into an escaped nursery after
;; with-nursery exits (normally or via exception) must raise an error instead
;; of resurrecting active credits, and nursery-cancelled? remains #t.
(let ((escaped-ok #f)
      (escaped-err #f)
      (rejected-ok #f)
      (rejected-err #f))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        (set! escaped-ok n)
        (fiber-spawn (lambda () (fiber-yield)) n)))
     (test-equal #t (nursery-cancelled? escaped-ok))
     (nursery-cancel! escaped-ok)
     (set! rejected-ok
       (with-exception-catcher
        (lambda (e) #t)
        (lambda () (fiber-spawn (lambda () #!void) escaped-ok) #f)))
     (with-exception-catcher
      (lambda (e) #!void)
      (lambda ()
        (with-nursery
         (lambda (n)
           (set! escaped-err n)
           (fiber-spawn (lambda () (raise 'nursery-err)) n)))))
     (test-equal #t (nursery-cancelled? escaped-err))
     (set! rejected-err
       (with-exception-catcher
        (lambda (e) #t)
        (lambda () (fiber-spawn (lambda () #!void) escaped-err) #f))))
   workers: (max 2 (min 4 (##current-vm-processor-count))))
  (test-equal #t rejected-ok)
  (test-equal #t rejected-err))

;;;============================================================================
;;; Tail-Recursive O(1)-Stack Channel Wakeup Cascade Stress (cap = 1 MPMC)

(let ()
  (let* ((p (max 2 (min 8 (##current-vm-processor-count))))
         (pairs 500)
         (ch (make-fiber-channel 1))
         (rx-sum (make-atomic-fxbox 0))
         (rx-cnt (make-atomic-fxbox 0))
         (tx-cnt (make-atomic-fxbox 0))
         (expected (fxquotient (fx* pairs (fx+ pairs 1)) 2)))
    (run-fibers
     (lambda ()
       (with-nursery
        (lambda (n)
          ;; Park a deep wave of receivers first, then trigger a deep wave of senders
          ;; on a cap=1 channel to exercise long alternating receiver/sender wakeup cascades.
          (let loop-r ((i 0))
            (if (fx< i pairs)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((v (fiber-recv! ch)))
                       (atomic-fxbox+/fetch! rx-sum v)
                       (atomic-fxbox+/fetch! rx-cnt 1)))
                   n)
                  (loop-r (fx+ i 1)))))
          (fiber-yield)
          (let loop-s ((i 1))
            (if (fx<= i pairs)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (fiber-send! ch i)
                     (atomic-fxbox+/fetch! tx-cnt 1))
                   n)
                  (loop-s (fx+ i 1))))))))
     workers: p)
    (test-equal pairs (atomic-fxbox-ref rx-cnt))
    (test-equal pairs (atomic-fxbox-ref tx-cnt))
    (test-equal expected (atomic-fxbox-ref rx-sum))))

;;;============================================================================
;;; Persistent Runtime Caller-Borrows-Carrier-0 Stress (Concurrency, Exceptions,
;;; Detached Child Handoff, Multi-OS-Thread Overlap & Concurrent Shutdown)

(let ()
  (let* ((p (max 2 (min 8 (##current-vm-processor-count))))
         (rt (make-fiber-runtime workers: p))
         (detached-done (make-atomic-fxbox 0)))
    ;; 1. Sequential block-on calls reuse carrier slot 0 and preserve caller TLS
    (let loop ((i 0) (acc 0))
      (if (fx< i 64)
          (let ((r (fiber-runtime-block-on
                    rt
                    (lambda ()
                      (let ((wid0 (fiber-carrier-wid)))
                        (with-nursery
                         (lambda (n)
                           (let sp ((j 0))
                             (if (fx< j 8)
                                 (begin
                                   (fiber-spawn
                                    (lambda ()
                                      (fiber-yield)
                                      (atomic-fxbox+/fetch! detached-done 1))
                                    n)
                                   (sp (fx+ j 1)))))))
                        (fx+ wid0 1))))))
            (loop (fx+ i 1) (fx+ acc r)))
          (test-equal 64 acc)))
    (test-equal (fx* 64 8) (atomic-fxbox-ref detached-done))
    ;; 2. Exception propagation from borrowed carrier 0 (after yield migration)
    (let ((caught
           (with-exception-catcher
            (lambda (e) e)
            (lambda ()
              (fiber-runtime-block-on
               rt
               (lambda ()
                 (fiber-yield)
                 (fiber-sleep! 0.001)
                 (raise 'borrowed-carrier0-boom)))))))
      (test-equal 'borrowed-carrier0-boom caught))
    ;; 3. Detached fibers spawned during block-on are drained by background workers
    ;;    after carrier 0 detaches, even while block-on returns immediately.
    (let ((bg-cnt (make-atomic-fxbox 0)))
      (fiber-runtime-block-on
       rt
       (lambda ()
         (let sp ((i 0))
           (if (fx< i 200)
               (begin
                 (fiber-spawn
                  (lambda ()
                    (fiber-yield)
                    (atomic-fxbox+/fetch! bg-cnt 1)))
                 (sp (fx+ i 1)))))
         'submitted))
      ;; 4. Concurrent dual-OS-thread block-on overlap (slot 0 + fallback path)
      (let* ((t1 (thread-start!
                  (make-thread
                   (lambda ()
                     (let lp ((k 0) (s 0))
                       (if (fx< k 32)
                           (lp (fx+ k 1)
                               (fx+ s (fiber-runtime-block-on
                                       rt
                                       (lambda ()
                                         (fiber-yield)
                                         (let ((ch (make-fiber-channel 1)))
                                           (with-nursery
                                            (lambda (n)
                                              (fiber-spawn (lambda () (fiber-send! ch 7)) n)
                                              (fiber-recv! ch))))))))
                           s))))))
             (t2 (thread-start!
                  (make-thread
                   (lambda ()
                     (let lp ((k 0) (s 0))
                       (if (fx< k 32)
                           (lp (fx+ k 1)
                               (fx+ s (fiber-runtime-block-on
                                       rt
                                       (lambda ()
                                         (fiber-sleep! 0.0005)
                                         11))))
                           s)))))))
        (test-equal (fx* 32 7) (thread-join! t1))
        (test-equal (fx* 32 11) (thread-join! t2)))
      ;; 5. Concurrent shutdown racing active borrowed block-on + blocking offload
      (let* ((started (make-atomic-fxbox 0))
             (t-blk (thread-start!
                     (make-thread
                      (lambda ()
                        (fiber-runtime-block-on
                         rt
                         (lambda ()
                           (atomic-fxbox-set! started 1)
                           (let ((v (fiber-await (fiber-spawn-blocking (lambda () 42)))))
                             (fiber-sleep! 0.002)
                             v))))))))
        (let wait-start ()
          (if (fx= (atomic-fxbox-ref started) 0)
              (begin (thread-yield!) (wait-start))))
        (fiber-runtime-shutdown! rt)
        (test-equal 42 (thread-join! t-blk)))
      ;; All 200 detached fibers from step 3 must have drained before shutdown returned
      (test-equal 200 (atomic-fxbox-ref bg-cnt))
      (test-equal #t (fiber-runtime-closed? rt))
      ;; Post-shutdown block-on must cleanly raise
      (test-equal #t
        (with-exception-catcher
         (lambda (e) #t)
         (lambda () (fiber-runtime-block-on rt (lambda () 1)) #f)))))

  ;; Persistent runtime deep-idle coexistence with plain Gambit threads & direct
  ;; wake into block-on, external spawn, and immediate shutdown.
  (let ((rt (make-fiber-runtime workers: 4)))
    (test-equal 1 (fiber-runtime-block-on rt (lambda () 1)))
    ;; Let background carriers enter deep-idle native condvar park
    (thread-sleep! 0.005)
    ;; Run 8 plain Gambit green threads while runtime is deep-idle
    (let ((gts (let lp ((i 0) (acc '()))
                 (if (fx< i 8)
                     (lp (fx+ i 1)
                         (cons (thread-start!
                                (make-thread
                                 (lambda ()
                                   (let slp ((k 0) (s 0))
                                     (if (fx< k 1000) (slp (fx+ k 1) (fx+ s 1)) s)))))
                               acc))
                     acc))))
      (for-each (lambda (t) (test-equal 1000 (thread-join! t))) gts))
    ;; Wake from deep-idle via borrowed block-on + nursery fan-out
    (test-equal 32
      (fiber-runtime-block-on
       rt
       (lambda ()
         (let ((c (make-atomic-fxbox 0)))
           (with-nursery
            (lambda (n)
              (let lp ((i 0))
                (if (fx< i 32)
                    (begin
                      (fiber-spawn (lambda () (atomic-fxbox-fetch-add! c 1)) n)
                      (lp (fx+ i 1)))))))
           (atomic-fxbox-ref c)))))
    ;; Re-enter deep-idle, then wake via external fiber-runtime-spawn
    (thread-sleep! 0.005)
    (let ((h (fiber-runtime-spawn rt (lambda () (fiber-sleep! 0.002) 77))))
      (test-equal 77 (fiber-runtime-join! h)))
    ;; Re-enter deep-idle, then shut down directly from deep-idle
    (thread-sleep! 0.005)
    (fiber-runtime-shutdown! rt)
    (test-equal #t (fiber-runtime-closed? rt)))

  ;; SWAR 8-byte ASCII & multi-byte UTF-8 line round-trip across boundary lengths
  (run-fibers
   (lambda ()
     (let* ((p (fiber-pipe))
            (r (make-fiber-fd-stream (car p)))
            (w (make-fiber-fd-stream (cdr p)))
            (br (make-fiber-buf-reader r 256))
            (bw (make-fiber-buf-writer w 256))
            (cases (list "" "x" "1234567" "12345678" "123456789"
                         "0123456789abcdef" "0123456789abcdef!"
                         (make-string 63 #\a) (make-string 64 #\b) (make-string 65 #\c)
                         "é" "0123456é" "01234567é" "hello-世界-utf8")))
       (for-each
        (lambda (s)
          (fiber-buf-write-string! bw s)
          (fiber-buf-write-string! bw "\n"))
        cases)
       (fiber-buf-flush! bw)
       (fiber-fd-stream-close! w)
       (for-each
        (lambda (expected)
          (test-equal expected (fiber-buf-read-line! br)))
        cases)
       (test-equal #!eof (fiber-buf-read-line! br))
       (fiber-fd-stream-close! r)))
   workers: 4))

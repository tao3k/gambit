;;;============================================================================
;;; 10. Adversarial Relaxed-Hint Channel Hammer (cap=0 & cap=1 across 12 cores)
;;;     Maximizes stale relaxed empty/full hints under extreme MPMC contention
;;;     to prove ZERO lost wakeups and exact sum conservation.

(let ((sum0 (make-atomic-fxbox 0))
      (sum1 (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (let ((ch0 (make-fiber-channel 0))
           (ch1 (make-fiber-channel 1)))
       (with-nursery
        (lambda (n)
          ;; 8 producers x 200 items on unbuffered cap=0 + 8 producers x 200 items on cap=1
          (let loop ((p 0))
            (if (fx< p 8)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let iloop ((i 1))
                       (if (fx<= i 200)
                           (begin (fiber-send! ch0 i) (iloop (fx+ i 1))))))
                   n)
                  (fiber-spawn
                   (lambda ()
                     (let iloop ((i 0) (s 0))
                       (if (fx< i 200)
                           (iloop (fx+ i 1) (fx+ s (fiber-recv! ch0)))
                           (atomic-fxbox+/fetch! sum0 s))))
                   n)
                  (fiber-spawn
                   (lambda ()
                     (let iloop ((i 1))
                       (if (fx<= i 200)
                           (begin (fiber-send! ch1 i) (iloop (fx+ i 1))))))
                   n)
                  (fiber-spawn
                   (lambda ()
                     (let iloop ((i 0) (s 0))
                       (if (fx< i 200)
                           (iloop (fx+ i 1) (fx+ s (fiber-recv! ch1)))
                           (atomic-fxbox+/fetch! sum1 s))))
                   n)
                  (loop (fx+ p 1))))))))))
  ;; Expected: 8 * (200 * 201 / 2) = 8 * 20100 = 160800 each
  (test-equal 160800 (atomic-fxbox-ref sum0))
  (test-equal 160800 (atomic-fxbox-ref sum1)))

;;;============================================================================
;;; 11. Adversarial Bounded Ring Channel (cap=3, cap=5) Strict FIFO + Direct
;;;     Handoff + Zero-Capture Nursery Abort with dynamic-wind After-Before-Join

;; 11a. Non-power-of-two cap=3 MPMC (8 producers x 8 consumers x 250 items)
(let ((sum3 (make-atomic-fxbox 0))
      (fifo-ok #t))
  (run-fibers
   (lambda ()
     (let ((ch3 (make-fiber-channel 3))
           (ch-fifo (make-fiber-channel 5)))
       (with-nursery
        (lambda (n)
          ;; Single-producer / single-consumer strict FIFO check across cap=5
          (fiber-spawn
           (lambda ()
             (let loop ((i 1))
               (if (fx<= i 1000)
                   (begin (fiber-send! ch-fifo i) (loop (fx+ i 1))))))
           n)
          (fiber-spawn
           (lambda ()
             (let loop ((expected 1))
               (if (fx<= expected 1000)
                   (let ((got (fiber-recv! ch-fifo)))
                     (if (not (fx= got expected)) (set! fifo-ok #f))
                     (loop (fx+ expected 1))))))
           n)
          ;; 8x8 MPMC hammer on non-power-of-two cap=3
          (let loop ((p 0))
            (if (fx< p 8)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let iloop ((i 1))
                       (if (fx<= i 250)
                           (begin (fiber-send! ch3 i) (iloop (fx+ i 1))))))
                   n)
                  (fiber-spawn
                   (lambda ()
                     (let iloop ((i 0) (s 0))
                       (if (fx< i 250)
                           (iloop (fx+ i 1) (fx+ s (fiber-recv! ch3)))
                           (atomic-fxbox+/fetch! sum3 s))))
                   n)
                  (loop (fx+ p 1))))))))))
  ;; Expected: 8 * (250 * 251 / 2) = 8 * 31375 = 251000
  (test-equal #t fifo-ok)
  (test-equal 251000 (atomic-fxbox-ref sum3)))

;; 11b. Zero-capture ##with-exception-handler nursery child abort MUST execute
;;      dynamic-wind after thunk BEFORE with-nursery returns/raises to parent!
(let ((after-ran (make-atomic-fxbox 0))
      (caught #f))
  (with-exception-catcher
   (lambda (e) (set! caught e))
   (lambda ()
     (run-fibers
      (lambda ()
        (with-nursery
         (lambda (n)
           (fiber-spawn
            (lambda ()
              (dynamic-wind
                (lambda () #!void)
                (lambda ()
                  (fiber-yield)
                  (raise 'c8-child-boom))
                (lambda ()
                  (atomic-fxbox+/fetch! after-ran 1))))
            n)))))))
  (test-equal 'c8-child-boom caught)
  (test-equal 1 (atomic-fxbox-ref after-ran)))

;;;============================================================================
;;; 12. Adversarial Overflow (>4096-fiber burst) + Sticky Victim Stealing +
;;;     Mixed Non-Null / Null Control-State Isolation Under Cross-Core Migration

(let ((overflow-done (make-atomic-fxbox 0))
      (clean-tc-ok (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     ;; 12a. 5,000 fibers in a single nursery forces local 4096-slot deque to
     ;;      spill into global-q and tests global-pending hint + sticky stealing.
     (with-nursery
      (lambda (n)
        (let loop ((i 0))
          (if (fx< i 5000)
              (begin
                (fiber-spawn
                 (lambda ()
                   (fiber-yield)
                   (atomic-fxbox+/fetch! overflow-done 1))
                 n)
                (loop (fx+ i 1)))))))
     ;; 12b. Interleave fibers WITH continuation marks (non-#f tc) and fibers
     ;;      WITHOUT marks (#f tc) to verify lazy #f write-barrier skip never leaks!
     (with-nursery
      (lambda (n)
        (let loop ((i 0))
          (if (fx< i 200)
              (begin
                (if (fx= (fxand i 1) 0)
                    (fiber-spawn
                     (lambda ()
                       (with-continuation-mark 'leak-check i
                         (begin
                           (fiber-yield)
                           (if (equal? (continuation-mark-set-first #f 'leak-check #f) i)
                               (atomic-fxbox+/fetch! clean-tc-ok 1)))))
                     n)
                    (fiber-spawn
                     (lambda ()
                       (fiber-yield)
                       (if (eq? (continuation-mark-set-first #f 'leak-check #f) #f)
                           (atomic-fxbox+/fetch! clean-tc-ok 1)))
                     n))
                (loop (fx+ i 1)))))))))
  (test-equal 5000 (atomic-fxbox-ref overflow-done))
  (test-equal 200 (atomic-fxbox-ref clean-tc-ok)))

;; External OS-thread <-> fiber-scheduler bidirectional channel bridge
;; (buffered cap=4 and unbuffered cap=0): verifies %fk-sched wakeup routing
;; from non-carrier OS threads with zero crashes and exact conservation.
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 8 p)))
       (n-msgs 200)
       (expected-sum (fxquotient (fx* n-msgs (fx- n-msgs 1)) 2)))
  (for-each
   (lambda (cap)
     (let ((to-fiber (make-fiber-channel cap))
           (to-os (make-fiber-channel cap)))
       (let ((os-sender
              (thread-start!
               (make-thread
                (lambda ()
                  (thread-sleep! 0.01)
                  (let loop ((i 0))
                    (if (fx< i n-msgs)
                        (begin
                          (fiber-send! to-fiber i)
                          (loop (fx+ i 1)))))
                  (fiber-channel-close! to-fiber)))))
             (os-receiver
              (thread-start!
               (make-thread
                (lambda ()
                  (let loop ((acc 0))
                    (let ((v (fiber-recv! to-os)))
                      (if (eof-object? v)
                          acc
                          (loop (fx+ acc v))))))))))
         (run-fibers
          (lambda ()
            (with-nursery
             (lambda (n)
               (let cloop ((k 0))
                 (if (fx< k 2)
                     (begin
                       (fiber-spawn
                        (lambda ()
                          (let rloop ()
                            (let ((v (fiber-recv! to-fiber)))
                              (if (not (eof-object? v))
                                  (begin
                                    (fiber-send! to-os v)
                                    (rloop))))))
                        n)
                       (cloop (fx+ k 1))))))))
          workers: w)
         (fiber-channel-close! to-os)
         (thread-join! os-sender)
         (test-equal expected-sum (thread-join! os-receiver)))))
   '(4 0)))

;; Cross-scheduler (sched-A <-> sched-B) channel bridge: two independent
;; run-fibers pools communicating across buffered & unbuffered channels
;; must route wakeups to each fiber's owning %fk-sched without corrupting
;; either scheduler's quiescence counters.
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 6 (fxmax 2 (fxquotient p 2)))))
       (n-req 250)
       (expected-sum (fx* 2 (fxquotient (fx* n-req (fx- n-req 1)) 2))))
  (for-each
   (lambda (cap)
     (let ((req (make-fiber-channel cap))
           (rep (make-fiber-channel cap)))
       (let ((tA (thread-start!
                  (make-thread
                   (lambda ()
                     (run-fibers
                      (lambda ()
                        (let loop ((i 0) (s 0))
                          (if (fx< i n-req)
                              (begin
                                (fiber-send! req i)
                                (loop (fx+ i 1) (fx+ s (fiber-recv! rep))))
                              (begin
                                (fiber-channel-close! req)
                                s))))
                      workers: w)))))
             (tB (thread-start!
                  (make-thread
                   (lambda ()
                     (run-fibers
                      (lambda ()
                        (let loop ((cnt 0))
                          (let ((v (fiber-recv! req)))
                            (if (eof-object? v)
                                cnt
                                (begin
                                  (fiber-send! rep (fx* v 2))
                                  (loop (fx+ cnt 1)))))))
                      workers: w))))))
         (test-equal expected-sum (thread-join! tA))
         (test-equal n-req (thread-join! tB)))))
   '(4 0)))

;; Non-blocking fiber-try-send! / fiber-try-recv! + fiber-channel-close!
;; drain ordering, idempotence, and post-close send rejection.
(let ((ch (make-fiber-channel 2)))
  (test-equal #f (fiber-channel-closed? ch))
  (test-equal 'empty (fiber-try-recv! ch 'empty))
  (test-equal #t (fiber-try-send! ch 'a))
  (test-equal #t (fiber-try-send! ch 'b))
  (test-equal #f (fiber-try-send! ch 'c))
  (fiber-channel-close! ch)
  (fiber-channel-close! ch) ;; idempotent close
  (test-equal #t (fiber-channel-closed? ch))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send! ch 'x) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-try-send! ch 'x) #f)))
  (test-equal 'a (fiber-try-recv! ch 'empty))
  (test-equal 'b (fiber-try-recv! ch 'empty))
  (test-equal #!eof (fiber-try-recv! ch 'empty))
  (test-equal #!eof (fiber-recv! ch)))

;; Concurrent channel close linearizability and waiter wakeup stress:
;; N receivers + N senders racing against concurrent fiber-channel-close!
;; across cap in {0, 1, 2, 4, 8} with GC; verifies zero lost wakeups,
;; exact item conservation for all successful sends, and clean termination.
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (n-peers (max 4 (min 12 p)))
       (rounds 20)
       (ok-rounds 0))
  (let rloop ((r 0))
    (if (fx< r rounds)
        (let* ((cap (vector-ref '#(0 1 2 4 8) (fxmodulo r 5)))
               (ch (make-fiber-channel cap))
               (sent-cnt (make-atomic-fxbox 0))
               (recv-cnt (make-atomic-fxbox 0))
               (err-cnt (make-atomic-fxbox 0))
               (rx-done (make-atomic-fxbox 0))
               (tx-done (make-atomic-fxbox 0)))
          (run-fibers
           (lambda ()
             (with-nursery
              (lambda (n)
                ;; Receivers loop until #!eof
                (let cloop ((i 0))
                  (if (fx< i n-peers)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (let lp ()
                             (let ((v (fiber-recv! ch)))
                               (if (eof-object? v)
                                   (atomic-fxbox+/fetch! rx-done 1)
                                   (begin
                                     (atomic-fxbox+/fetch! recv-cnt 1)
                                     (lp))))))
                         n)
                        (cloop (fx+ i 1)))))
                ;; Senders push until closed exception
                (let sloop ((i 0))
                  (if (fx< i n-peers)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (with-exception-catcher
                            (lambda (e)
                              (atomic-fxbox+/fetch! err-cnt 1)
                              (atomic-fxbox+/fetch! tx-done 1))
                            (lambda ()
                              (let lp ((k 0))
                                (if (fx< k 80)
                                    (begin
                                      (fiber-send! ch k)
                                      (atomic-fxbox+/fetch! sent-cnt 1)
                                      (if (fx= (fxand k 15) 15) (fiber-yield))
                                      (lp (fx+ k 1)))
                                    (atomic-fxbox+/fetch! tx-done 1))))))
                         n)
                        (sloop (fx+ i 1)))))
                ;; Closer races concurrently after brief yield
                (fiber-spawn
                 (lambda ()
                   (let y ((k 0))
                     (if (fx< k (fx+ 2 (fxmodulo r 5)))
                         (begin (fiber-yield) (y (fx+ k 1)))))
                   (if (fx= (fxand r 7) 7) (##gc))
                   (fiber-channel-close! ch))
                 n))))
           workers: w)
          (if (and (fx= (atomic-fxbox-ref rx-done) n-peers)
                   (fx= (atomic-fxbox-ref tx-done) n-peers)
                   (fx= (atomic-fxbox-ref sent-cnt) (atomic-fxbox-ref recv-cnt)))
              (set! ok-rounds (fx+ ok-rounds 1)))
          (rloop (fx+ r 1)))))
  (test-equal rounds ok-rounds))

;; Scheduler boundary guards: fiber-yield outside run-fibers, nursery-cancel! /
;; nursery-cancelled? type checks, and cross-scheduler nursery spawn rejection.
(test-equal #t
  (with-exception-catcher (lambda (e) #t) (lambda () (fiber-yield) #f)))
(test-equal #t
  (with-exception-catcher (lambda (e) #t) (lambda () (nursery-cancel! 123) #f)))
(test-equal #t
  (with-exception-catcher (lambda (e) #t) (lambda () (nursery-cancelled? 123) #f)))

;; Cross-scheduler nursery spawn must raise cleanly instead of corrupting
;; batched completion credits across distinct run-fibers pools.
(let ((ch-n (make-fiber-channel 1))
      (ch-done (make-fiber-channel 1)))
  (let ((tA (thread-start!
             (make-thread
              (lambda ()
                (run-fibers
                 (lambda ()
                   (with-nursery
                    (lambda (nA)
                      (fiber-send! ch-n nA)
                      (fiber-recv! ch-done))))
                 workers: 2)))))
        (tB (thread-start!
             (make-thread
              (lambda ()
                (run-fibers
                 (lambda ()
                   (let ((nA (fiber-recv! ch-n)))
                     (let ((rejected
                            (with-exception-catcher
                             (lambda (e) #t)
                             (lambda () (fiber-spawn (lambda () #!void) nA) #f))))
                       (fiber-send! ch-done 'ok)
                       rejected)))
                 workers: 2))))))
    (test-equal #t (thread-join! tB))
    (thread-join! tA)))

;; Cooperative structured nursery cancellation: explicit nursery-cancel! from
;; both a sibling fiber and an external OS thread, preserving with-finally
;; cleanup and waiting for full child quiescence before with-nursery returns.
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (n-workers (max 4 (min 12 p)))
       (cleaned (make-atomic-fxbox 0))
       (saw-cancel (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        (test-equal #f (nursery-cancelled? n))
        (let loop ((i 0))
          (if (fx< i n-workers)
              (begin
                (fiber-spawn
                 (lambda ()
                   (with-finally
                    (lambda ()
                      (let spin ()
                        (if (nursery-cancelled? n)
                            (atomic-fxbox+/fetch! saw-cancel 1)
                            (begin (fiber-yield) (spin)))))
                    (lambda ()
                      (atomic-fxbox+/fetch! cleaned 1))))
                 n)
                (loop (fx+ i 1)))))
        ;; Trigger cancellation from an external OS thread (idempotent)
        (let ((ext (thread-start!
                    (make-thread
                     (lambda ()
                       (thread-sleep! 0.01)
                       (nursery-cancel! n)
                       (nursery-cancel! n))))))
          (thread-join! ext))
        (test-equal #t (nursery-cancelled? n)))))
   workers: w)
  (test-equal n-workers (atomic-fxbox-ref saw-cancel))
  (test-equal n-workers (atomic-fxbox-ref cleaned)))

;; Error-triggered automatic nursery cancellation across P cores: first child
;; exception automatically marks nursery-cancelled? = #t for all siblings while
;; with-nursery still waits for every sibling's with-finally cleanup before
;; re-raising the error.
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (n-siblings (max 4 (min 12 p)))
       (cleaned (make-atomic-fxbox 0))
       (saw-cancel (make-atomic-fxbox 0)))
  (test-equal 'child-boom
    (with-exception-catcher
     (lambda (e) e)
     (lambda ()
       (run-fibers
        (lambda ()
          (with-nursery
           (lambda (n)
             (let loop ((i 0))
               (if (fx< i n-siblings)
                   (begin
                     (fiber-spawn
                      (lambda ()
                        (with-finally
                         (lambda ()
                           (let spin ()
                             (if (nursery-cancelled? n)
                                 (atomic-fxbox+/fetch! saw-cancel 1)
                                 (begin (fiber-yield) (spin)))))
                         (lambda ()
                           (atomic-fxbox+/fetch! cleaned 1))))
                      n)
                     (loop (fx+ i 1)))))
             (fiber-spawn
              (lambda ()
                (fiber-yield)
                (fiber-yield)
                (raise 'child-boom))
              n))))
        workers: w))))
  (test-equal n-siblings (atomic-fxbox-ref saw-cancel))
  (test-equal n-siblings (atomic-fxbox-ref cleaned)))

;; Lock-free batched channel send/recv: exact FIFO order, partial batches when
;; bounded ring is nearly full/empty, slice offsets, wrap-around across ring
;; boundaries, post-close drain before #!eof, and bounds/type validation.
(let ((ch (make-fiber-channel 4))
      (in (vector 'a 'b 'c 'd 'e 'f))
      (out (make-vector 6 #f)))
  ;; Argument & bounds validation
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-try-send-batch! 'not-ch in) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-try-recv-batch! 'not-ch out) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-try-send-batch! ch 'not-vec) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-try-recv-batch! ch 'not-vec) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-try-send-batch! ch in -1 2) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-try-send-batch! ch in 5 2) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-try-recv-batch! ch out 4 3) #f)))
  ;; Empty channel returns 0; zero-length batch is a no-op
  (test-equal 0 (fiber-try-recv-batch! ch out))
  (test-equal 0 (fiber-try-send-batch! ch in 0 0))
  (test-equal 0 (fiber-try-recv-batch! ch out 0 0))
  ;; Partial cap-clamped push of 6 into cap=4 -> pushes 4, then 0 when full
  (test-equal 4 (fiber-try-send-batch! ch in 0 6))
  (test-equal 0 (fiber-try-send-batch! ch in 4 2))
  ;; Pop 2 into out[1..2], push remaining 2 ('e 'f) wrapping around ring
  (test-equal 2 (fiber-try-recv-batch! ch out 1 2))
  (test-equal 'a (vector-ref out 1))
  (test-equal 'b (vector-ref out 2))
  (test-equal 2 (fiber-try-send-batch! ch in 4 2))
  ;; Close channel while 4 items ('c 'd 'e 'f) remain buffered
  (fiber-channel-close! ch)
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-try-send-batch! ch in 0 1) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-try-send-batch! ch in 0 0) #f)))
  ;; Drain all 4 buffered items in exact FIFO order before #!eof
  (test-equal 4 (fiber-try-recv-batch! ch out 0 6))
  (test-equal 'c (vector-ref out 0))
  (test-equal 'd (vector-ref out 1))
  (test-equal 'e (vector-ref out 2))
  (test-equal 'f (vector-ref out 3))
  (test-equal #!eof (fiber-try-recv-batch! ch out 0 4)))

;; Unbuffered (cap = 0) batched try-send/try-recv fallback + parked waiter handoff.
(let ((ch (make-fiber-channel 0))
      (out (make-vector 4 #f)))
  (test-equal 0 (fiber-try-send-batch! ch '#(1 2 3)))
  (test-equal 0 (fiber-try-recv-batch! ch out))
  (let ((got (make-vector 2 #f)))
    (run-fibers
     (lambda ()
       (with-nursery
        (lambda (n)
          (fiber-spawn (lambda () (vector-set! got 0 (fiber-recv! ch))) n)
          (fiber-spawn (lambda () (vector-set! got 1 (fiber-recv! ch))) n)
          (let spin ((sent 0))
            (if (fx< sent 2)
                (let ((k (fiber-try-send-batch! ch '#(10 20) sent (fx- 2 sent))))
                  (if (fx= k 0) (fiber-yield))
                  (spin (fx+ sent k))))))))
     workers: 2)
    (test-equal 30 (fx+ (vector-ref got 0) (vector-ref got 1))))
  (fiber-channel-close! ch)
  (test-equal #!eof (fiber-try-recv-batch! ch out)))

;; Multi-core MPMC mixed single + batched send/recv conservation & Dekker waiter
;; wakeup stress across non-power-of-two (cap = 12) and power-of-two (cap = 16)
;; rings with concurrent GC and channel close.
(for-each
 (lambda (cap)
   (let* ((p (##current-vm-processor-count))
          (w (max 2 (min 12 p)))
          (n-prod (max 2 (min 6 p)))
          (n-cons (max 2 (min 6 p)))
          (per-prod 4000)
          (total-items (fx* n-prod per-prod))
          (ch (make-fiber-channel cap))
          (done-prods (make-atomic-fxbox 0))
          (recv-cnt (make-atomic-fxbox 0))
          (recv-sum (make-atomic-fxbox 0))
          (expected-sum (fx* n-prod (fxquotient (fx* per-prod (fx- per-prod 1)) 2))))
     (run-fibers
      (lambda ()
        (with-nursery
         (lambda (n)
           ;; Producers: alternate batched try-send (batch 8) and blocking send
           (let ploop ((id 0))
             (if (fx< id n-prod)
                 (begin
                   (fiber-spawn
                    (lambda ()
                      (let ((buf (make-vector 8 0)))
                        (let lp ((i 0))
                          (if (fx< i per-prod)
                              (if (fx= (fxand i 31) 0)
                                  (begin
                                    (fiber-send! ch i)
                                    (lp (fx+ i 1)))
                                  (let ((b (min 8 (fx- per-prod i))))
                                    (let fill ((j 0))
                                      (if (fx< j b)
                                          (begin
                                            (vector-set! buf j (fx+ i j))
                                            (fill (fx+ j 1)))))
                                    (let push ((off 0))
                                      (if (fx< off b)
                                          (let ((k (fiber-try-send-batch! ch buf off (fx- b off))))
                                            (if (fx> k 0)
                                                (push (fx+ off k))
                                                (begin
                                                  (fiber-send! ch (vector-ref buf off))
                                                  (push (fx+ off 1)))))))
                                    (lp (fx+ i b))))))
                        (if (fx= (fx+ (atomic-fxbox+/fetch! done-prods 1) 1) n-prod)
                            (fiber-channel-close! ch))))
                    n)
                   (ploop (fx+ id 1)))))
           ;; Consumers: alternate batched try-recv (batch 8) and blocking recv
           (let cloop ((id 0))
             (if (fx< id n-cons)
                 (begin
                   (fiber-spawn
                    (lambda ()
                      (let ((buf (make-vector 8 #f)))
                        (let lp ((local-cnt 0) (local-sum 0) (step 0))
                          (let ((r (fiber-try-recv-batch! ch buf 0 8)))
                            (cond
                              ((eof-object? r)
                               (atomic-fxbox+/fetch! recv-cnt local-cnt)
                               (atomic-fxbox+/fetch! recv-sum local-sum))
                              ((fx> r 0)
                               (let acc ((j 0) (s local-sum))
                                 (if (fx< j r)
                                     (acc (fx+ j 1) (fx+ s (vector-ref buf j)))
                                     (lp (fx+ local-cnt r) s (fx+ step 1)))))
                              (else
                               (let ((v (fiber-recv! ch)))
                                 (if (eof-object? v)
                                     (begin
                                       (atomic-fxbox+/fetch! recv-cnt local-cnt)
                                       (atomic-fxbox+/fetch! recv-sum local-sum))
                                     (lp (fx+ local-cnt 1) (fx+ local-sum v) (fx+ step 1))))))))))
                    n)
                   (cloop (fx+ id 1))))))))
      workers: w)
     (test-equal total-items (atomic-fxbox-ref recv-cnt))
     (test-equal expected-sum (atomic-fxbox-ref recv-sum))))
 '(12 16))

;; Blocking fiber-send-batch! / fiber-recv-batch!: full delivery exceeding ring
;; capacity, non-empty batch receive on open channels, pre-close FIFO drain
;; before #!eof, unbuffered (cap = 0) rendezvous, and bounds/type validation.
(let ((ch (make-fiber-channel 4))
      (v (make-vector 4 #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-batch! 'not-ch v) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-recv-batch! 'not-ch v) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-batch! ch 'not-vec) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-recv-batch! ch 'not-vec) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-batch! ch v 3 2) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-recv-batch! ch v -1 1) #f)))
  (test-equal 0 (fiber-send-batch! ch v 0 0))
  (test-equal 0 (fiber-recv-batch! ch v 0 0)))

(for-each
 (lambda (cap)
   (let* ((p (##current-vm-processor-count))
          (w (max 2 (min 12 p)))
          (ch (make-fiber-channel cap))
          (n-items 2000)
          (got-vec (make-vector n-items -1))
          (got-len 0))
     (run-fibers
      (lambda ()
        (with-nursery
         (lambda (n)
           ;; Producer sends batches larger than ring capacity (chunk = 16 > cap)
           (fiber-spawn
            (lambda ()
              (let ((sbuf (make-vector 16 0)))
                (let lp ((i 0))
                  (if (fx< i n-items)
                      (let ((c (min 16 (fx- n-items i))))
                        (let fill ((j 0))
                          (if (fx< j c)
                              (begin
                                (vector-set! sbuf j (fx+ i j))
                                (fill (fx+ j 1)))))
                        (let ((sent (fiber-send-batch! ch sbuf 0 c)))
                          (if (not (fx= sent c))
                              (error "blocking send-batch short write" sent c)))
                        (lp (fx+ i c))))))
                (fiber-channel-close! ch))
            n)
           ;; Consumer blocks via fiber-recv-batch! until #!eof; verifies exact FIFO order
           (fiber-spawn
            (lambda ()
              (let ((rbuf (make-vector 11 #f)))
                (let lp ((pos 0))
                  (let ((k (fiber-recv-batch! ch rbuf 0 11)))
                    (if (eof-object? k)
                        (set! got-len pos)
                        (begin
                          (if (fx<= k 0)
                              (error "blocking recv-batch returned non-positive" k))
                          (let cp ((j 0))
                            (if (fx< j k)
                                (begin
                                  (vector-set! got-vec (fx+ pos j) (vector-ref rbuf j))
                                  (cp (fx+ j 1)))))
                          (lp (fx+ pos k))))))))
            n))))
      workers: w)
     (test-equal n-items got-len)
     (let chk ((i 0) (bad 0))
       (if (fx= i n-items)
           (test-equal 0 bad)
           (chk (fx+ i 1) (if (fx= (vector-ref got-vec i) i) bad (fx+ bad 1)))))))
 '(0 4 12))

;; Multi-channel fiber-select / fiber-select-ops: validation, default branch,
;; immediate fast hit, fair rotation, unbuffered/buffered blocking recv & send,
;; channel close wakeup, and 12-core 4-channel MPMC fan-in stress.
(let ((c1 (make-fiber-channel 2))
      (c2 (make-fiber-channel 2)))
  ;; Validation
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-select-ops '()) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-select-ops (list (cons 'recv 'bad))) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-select-ops (list (list 'send 'bad 1))) #f)))
  (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-select-ops (list (cons 'bogus c1))) #f)))
  ;; Default branch fires when no channel is ready
  (test-equal 'none
    (fiber-select
      (recv: c1 (v) (list 'c1 v))
      (recv: c2 (v) (list 'c2 v))
      (default: 'none)))
  ;; Immediate fast hit skips default
  (fiber-try-send! c2 'hello)
  (test-equal '(c2 hello)
    (fiber-select
      (recv: c1 (v) (list 'c1 v))
      (recv: c2 (v) (list 'c2 v))
      (default: 'none)))
  ;; Send clause succeeds immediately when space available
  (test-equal 'sent-c1
    (fiber-select
      (recv: c2 (v) (list 'recv v))
      (send: c1 'world () 'sent-c1)
      (default: 'none)))
  (test-equal 'world (fiber-try-recv! c1 #f)))

;; Fair rotation across 4 simultaneously ready channels (zero starvation).
(let ((chs (vector (make-fiber-channel 64)
                   (make-fiber-channel 64)
                   (make-fiber-channel 64)
                   (make-fiber-channel 64)))
      (hits (make-vector 4 0)))
  (let fill ((i 0))
    (if (fx< i 4)
        (begin
          (let lp ((k 0))
            (if (fx< k 64)
                (begin (fiber-try-send! (vector-ref chs i) i) (lp (fx+ k 1)))))
          (fill (fx+ i 1)))))
  (let poll ((k 0))
    (if (fx< k 160)
        (begin
          (call-with-values
           (lambda ()
             (fiber-select-ops
              (list (cons 'recv (vector-ref chs 0))
                    (cons 'recv (vector-ref chs 1))
                    (cons 'recv (vector-ref chs 2))
                    (cons 'recv (vector-ref chs 3)))))
           (lambda (idx val)
             (vector-set! hits idx (fx+ (vector-ref hits idx) 1))
             (fiber-try-send! (vector-ref chs idx) val)))
          (poll (fx+ k 1)))))
  (test-equal #t (and (fx> (vector-ref hits 0) 0)
                      (fx> (vector-ref hits 1) 0)
                      (fx> (vector-ref hits 2) 0)
                      (fx> (vector-ref hits 3) 0))))

;; Blocking fiber-select wakes cleanly on channel close (both buffered & unbuffered)
;; and on blocking mixed send:/recv: rendezvous.
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (c-buf (make-fiber-channel 2))
       (c-unbuf (make-fiber-channel 0))
       (close-res #f)
       (send-res #f)
       (recv-val #f))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        ;; Test 1: parked select wakes on close of c-buf
        (fiber-spawn
         (lambda ()
           (set! close-res
             (fiber-select
               (recv: c-buf (v) (if (eof-object? v) 'eof-buf v))
               (recv: c-unbuf (v) (list 'unbuf v)))))
         n)
        (fiber-spawn
         (lambda ()
           (fiber-yield)
           (fiber-yield)
           (fiber-channel-close! c-buf))
         n)))
     ;; Test 2: blocking send: select on unbuffered c-unbuf wakes when receiver arrives
     (let ((c-other (make-fiber-channel 1)))
       (with-nursery
        (lambda (n)
          (fiber-spawn
           (lambda ()
             (set! send-res
               (fiber-select
                 (recv: c-other (v) (list 'other v))
                 (send: c-unbuf 4242 () 'sent-unbuf))))
           n)
          (fiber-spawn
           (lambda ()
             (fiber-yield)
             (fiber-yield)
             (set! recv-val (fiber-recv! c-unbuf)))
           n)))))
   workers: w)
  (test-equal 'eof-buf close-res)
  (test-equal 'sent-unbuf send-res)
  (test-equal 4242 recv-val))

;; Multi-core 4-channel (mixed cap in {0, 1, 4, 8}) fan-in select stress:
;; 4 producers x 500 items = 2,000 items consumed by 4 competing selector fibers
;; with dynamic active-channel pruning on #!eof; verifies exact item & sum
;; conservation, zero lost wakeups, and zero double-resumes.
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (c0 (make-fiber-channel 0))
       (c1 (make-fiber-channel 1))
       (c2 (make-fiber-channel 4))
       (c3 (make-fiber-channel 8))
       (chs (vector c0 c1 c2 c3))
       (per-prod 500)
       (total-items (fx* 4 per-prod))
       (expected-sum (fx* 4 (fxquotient (fx* per-prod (fx- per-prod 1)) 2)))
       (recv-cnt (make-atomic-fxbox 0))
       (recv-sum (make-atomic-fxbox 0)))
  (run-fibers
   (lambda ()
     (with-nursery
      (lambda (n)
        ;; 4 producers
        (let ploop ((id 0))
          (if (fx< id 4)
              (let ((ch (vector-ref chs id)))
                (fiber-spawn
                 (lambda ()
                   (let lp ((k 0))
                     (if (fx< k per-prod)
                         (begin
                           (fiber-send! ch k)
                           (if (fx= (fxand k 31) 31) (fiber-yield))
                           (lp (fx+ k 1)))))
                   (fiber-channel-close! ch))
                 n)
                (ploop (fx+ id 1)))))
        ;; 4 competing selector consumers dynamically pruning closed channels
        (let cloop ((cid 0))
          (if (fx< cid 4)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let lp ((active (list c0 c1 c2 c3)) (cnt 0) (sum 0))
                     (if (null? active)
                         (begin
                           (atomic-fxbox+/fetch! recv-cnt cnt)
                           (atomic-fxbox+/fetch! recv-sum sum))
                         (let ((ops (map (lambda (c) (cons 'recv c)) active)))
                           (call-with-values
                            (lambda () (fiber-select-ops ops))
                            (lambda (idx v)
                              (if (eof-object? v)
                                  (let ((dead (list-ref active idx)))
                                    (let rm ((xs active) (acc '()))
                                      (cond
                                        ((null? xs) (lp (reverse acc) cnt sum))
                                        ((eq? (car xs) dead) (rm (cdr xs) acc))
                                        (else (rm (cdr xs) (cons (car xs) acc))))))
                                  (lp active (fx+ cnt 1) (fx+ sum v)))))))))
                 n)
                (cloop (fx+ cid 1))))))))
   workers: w)
  (test-equal total-items (atomic-fxbox-ref recv-cnt))
  (test-equal expected-sum (atomic-fxbox-ref recv-sum)))

;; Non-blocking fiber-sleep!, fiber-select timeout:, and broadcast
;; nursery-cancel-channel structured cancellation integration.
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-sleep! -1) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-sleep! 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (nursery-cancel-channel 'bad) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-select-ops '() #f -1) #f)))

;; 100 concurrent sleeping fibers on 2 carriers complete in parallel (~15ms,
;; NOT 100 * 15ms = 1.5s), proving carriers never block on fiber-sleep!.
(let ((slept (make-atomic-fxbox 0))
      (t0 (real-time)))
  (run-fibers
   (lambda ()
     (fiber-sleep! 0)
     (with-nursery
      (lambda (n)
        (let lp ((i 0))
          (if (fx< i 100)
              (begin
                (fiber-spawn
                 (lambda ()
                   (fiber-sleep! 0.015)
                   (atomic-fxbox+/fetch! slept 1))
                 n)
                (lp (fx+ i 1))))))))
   workers: 2)
  (test-equal 100 (atomic-fxbox-ref slept))
  (test-equal #t (< (- (real-time) t0) 0.5)))

;; fiber-select timeout: fires on expiry, cancels cleanly on channel win
;; (10s timeout exits in < 0.2s!), and handles immediate timeout: 0.
(let ((to0 #f)
      (to-fired #f)
      (ch-won #f)
      (t0 (real-time)))
  (run-fibers
   (lambda ()
     (let ((c-idle (make-fiber-channel 1))
           (c-fast (make-fiber-channel 1)))
       (set! to0
         (fiber-select
           (recv: c-idle (v) (list 'got v))
           (timeout: 0 'timed-out-0)))
       (set! to-fired
         (fiber-select
           (recv: c-idle (v) (list 'got v))
           (timeout: 0.015 'timed-out-15ms)))
       (with-nursery
        (lambda (n)
          (fiber-spawn
           (lambda ()
             (fiber-sleep! 0.005)
             (fiber-send! c-fast 'fast-msg))
           n)
          (set! ch-won
            (fiber-select
              (recv: c-fast (v) v)
              (timeout: 10.0 'should-not-timeout)))))))
   workers: 2)
  (test-equal 'timed-out-0 to0)
  (test-equal 'timed-out-15ms to-fired)
  (test-equal 'fast-msg ch-won)
  (test-equal #t (< (- (real-time) t0) 0.5)))

;; Broadcast nursery-cancel-channel:
;; (a) N parked fiber-select workers wake immediately on nursery-cancel!
;; (b) sibling exception automatically closes nursery-cancel-channel
;; (c) calling nursery-cancel-channel AFTER nursery-cancel! returns closed ch
(let* ((p (##current-vm-processor-count))
       (w (max 2 (min 12 p)))
       (n-waiters (max 4 (min 12 p)))
       (woken-cancel (make-atomic-fxbox 0))
       (woken-err (make-atomic-fxbox 0))
       (same-ch? #f)
       (post-cancel-closed? #f)
       (post-cancel-eof? #f))
  (run-fibers
   (lambda ()
     ;; (a) explicit nursery-cancel! broadcasts to all parked select waiters
     (with-nursery
      (lambda (n)
        (let ((work (make-fiber-channel 1))
              (done (nursery-cancel-channel n)))
          (set! same-ch? (eq? done (nursery-cancel-channel n)))
          (let lp ((i 0))
            (if (fx< i n-waiters)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (fiber-select
                       (recv: work (v) v)
                       (recv: done (_eof)
                         (atomic-fxbox+/fetch! woken-cancel 1))))
                   n)
                  (lp (fx+ i 1)))))
          (fiber-sleep! 0.01)
          (nursery-cancel! n))))
     ;; (b) sibling error auto-closes nursery-cancel-channel for all waiters
     (with-exception-catcher
      (lambda (e) e)
      (lambda ()
        (with-nursery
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
                            (atomic-fxbox+/fetch! woken-err 1))))
                      n)
                     (lp (fx+ i 1)))))
             (fiber-spawn
              (lambda ()
                (fiber-sleep! 0.01)
                (raise 'cancel-ch-boom))
              n))))))
     ;; (c) cancel BEFORE creating nursery-cancel-channel -> already closed
     (with-nursery
      (lambda (n)
        (nursery-cancel! n)
        (let ((done (nursery-cancel-channel n)))
          (set! post-cancel-closed? (fiber-channel-closed? done))
          (set! post-cancel-eof? (eof-object? (fiber-try-recv! done 'empty)))))))
   workers: w)
  (test-equal #t same-ch?)
  (test-equal n-waiters (atomic-fxbox-ref woken-cancel))
  (test-equal n-waiters (atomic-fxbox-ref woken-err))
  (test-equal #t post-cancel-closed?)
  (test-equal #t post-cancel-eof?))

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

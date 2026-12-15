;;;============================================================================

;;; File: "channels-batch.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fused Request-Reply Exchange, Batched I/O, & Unbounded Channel Tests

;;;----------------------------------------------------------------------------
;;; Fused Direct Request-Reply Exchange (fiber-send-recv!) & SPSC Backpressure

;; Validation
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-recv! 'bad (make-fiber-channel 1) 1) #f)))
(test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-recv! (make-fiber-channel 1) 1 'bad) #f)))

(run-fibers
 (lambda ()
   ;; 1. Bounded MPMC, bounded SPSC (cap=1 & cap=8), and unbuffered (cap=0) ping-pong
   (for-each
    (lambda (spec)
      (let ((c1 (car spec))
            (c2 (cdr spec))
            (rounds 2000)
            (sum 0))
        (with-nursery
         (lambda (nu)
           (fiber-spawn
            (lambda ()
              (let ((first (fiber-recv! c1)))
                (let lp ((i 1) (v first))
                  (if (fx< i rounds)
                      (lp (fx+ i 1) (fiber-send-recv! c2 (fx+ v 1) c1))
                      (fiber-send! c2 (fx+ v 1))))))
            nu)
           (fiber-spawn
            (lambda ()
              (let lp ((i 0) (acc 0))
                (if (fx< i rounds)
                    (let ((reply (fiber-send-recv! c1 i c2)))
                      (lp (fx+ i 1) (fx+ acc reply)))
                    (set! sum acc))))
            nu)))
        ;; sum_{i=0}^{1999} (i + 1) = 2000 * 2001 / 2 = 2001000
        (test-equal 2001000 sum)))
    (list
     (cons (make-fiber-channel 1) (make-fiber-channel 1))
     (cons (make-fiber-channel 8) (make-fiber-channel 8))
     (cons (make-fiber-spsc-channel 1) (make-fiber-spsc-channel 1))
     (cons (make-fiber-spsc-channel 8) (make-fiber-spsc-channel 8))
     (cons (make-fiber-channel 0) (make-fiber-channel 0))))

   ;; 2. Same-channel fallback, closed channels, and parameterize (tc != #f)
   (let ((ch (make-fiber-channel 4)))
     (test-equal 'self-msg (fiber-send-recv! ch 'self-msg ch)))
   (let ((c1 (make-fiber-channel 2))
         (c2 (make-fiber-channel 2)))
     (fiber-channel-close! c2)
     (test-equal #!eof (fiber-send-recv! c1 'ok c2))
     (test-equal 'ok (fiber-recv! c1))
     (fiber-channel-close! c1)
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-recv! c1 'fail c2) #f))))
   (let ((p (make-parameter 'outer))
         (c1 (make-fiber-channel 2))
         (c2 (make-fiber-channel 2))
         (got #f))
     (with-nursery
      (lambda (nu)
        (fiber-spawn
         (lambda ()
           (let ((v (fiber-recv! c1)))
             (fiber-send! c2 (list v (p)))))
         nu)
        (fiber-spawn
         (lambda ()
           (parameterize ((p 'inner))
             (set! got (list (fiber-send-recv! c1 'hello c2) (p)))))
         nu)))
     (test-equal '((hello outer) inner) got))

   ;; 2b. Mid-exchange explicit GC regression (promotes parked continuation to heap)
   (let ((c1 (make-fiber-spsc-channel 8))
         (c2 (make-fiber-spsc-channel 8))
         (sum 0))
     (with-nursery
      (lambda (nu)
        (fiber-spawn
         (lambda ()
           (let ((first (fiber-recv! c1)))
             (let lp ((i 1) (v first))
               (if (or (fx= i 2) (fx= i 7) (fx= i 15)) (##gc))
               (if (fx< i 25)
                   (lp (fx+ i 1) (fiber-send-recv! c2 (fx+ v 1) c1))
                   (fiber-send! c2 (fx+ v 1))))))
         nu)
        (fiber-spawn
         (lambda ()
           (let lp ((i 0) (acc 0))
             (if (fx< i 25)
                 (lp (fx+ i 1) (fx+ acc (fiber-send-recv! c1 i c2)))
                 (set! sum acc))))
         nu)))
     (test-equal 325 sum))

   ;; 3. Multi-pair SMP stress + background fiber fairness check
   (let ((done-bg (make-atomic-fxbox 0))
         (pair-sum (make-atomic-fxbox 0)))
     (with-nursery
      (lambda (nu)
        (fiber-spawn
         (lambda ()
           (let lp ((i 0))
             (if (fx< i 200)
                 (begin (fiber-yield) (lp (fx+ i 1)))))
           (atomic-fxbox-set! done-bg 1))
         nu)
        (let plp ((k 0))
          (if (fx< k 4)
              (let ((c1 (make-fiber-spsc-channel 4))
                    (c2 (make-fiber-spsc-channel 4)))
                (fiber-spawn
                 (lambda ()
                   (let ((first (fiber-recv! c1)))
                     (let lp ((i 1) (v first))
                       (if (fx< i 1000)
                           (lp (fx+ i 1) (fiber-send-recv! c2 (fx+ v 1) c1))
                           (fiber-send! c2 (fx+ v 1))))))
                 nu)
                (fiber-spawn
                 (lambda ()
                   (let lp ((i 0) (acc 0))
                     (if (fx< i 1000)
                         (lp (fx+ i 1) (fx+ acc (fiber-send-recv! c1 i c2)))
                         (atomic-fxbox+/fetch! pair-sum acc))))
                 nu)
                (plp (fx+ k 1)))))))
     (test-equal 1 (atomic-fxbox-ref done-bg))
     (test-equal (fx* 4 500500) (atomic-fxbox-ref pair-sum)))

   ;; 4. SPSC frozen-producer inline refill backpressure stress across cap=1, 4, 16
   (for-each
    (lambda (cap)
      (let ((ch (make-fiber-spsc-channel cap))
            (total 8000)
            (got 0)
            (bad 0))
        (with-nursery
         (lambda (nu)
           (fiber-spawn
            (lambda ()
              (let lp ((i 0))
                (if (fx< i total)
                    (begin
                      (fiber-send! ch i)
                      (lp (fx+ i 1)))))
              (fiber-channel-close! ch))
            nu)
           (fiber-spawn
            (lambda ()
              (let lp ((exp 0))
                (let ((v (fiber-recv! ch)))
                  (if (not (eof-object? v))
                      (begin
                        (if (not (fx= v exp)) (set! bad (fx+ bad 1)))
                        (set! got (fx+ got 1))
                        (lp (fx+ exp 1)))))))
            nu)))
        (test-equal total got)
        (test-equal 0 bad)))
    '(1 4 16))

   ;; 5. Non-blocking bulk drain (fiber-channel-drain!) on MPMC & SPSC channels
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-channel-drain! 'bad (make-vector 4)) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-channel-drain! (make-fiber-channel 4) 'bad) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-channel-drain! (make-fiber-channel 4) (make-vector 2) 1 5) #f)))
   (for-each
    (lambda (make-ch)
      (let ((ch (make-ch 8))
            (out (make-vector 10 #f)))
        (test-equal 0 (fiber-channel-drain! ch out))
        (test-equal 0 (fiber-channel-drain! ch out 0 0))
        (let lp ((i 0))
          (if (fx< i 6)
              (begin (fiber-send! ch (fx* i 10)) (lp (fx+ i 1)))))
        (test-equal 4 (fiber-channel-drain! ch out 1 4))
        (test-equal '#(#f 0 10 20 30 #f #f #f #f #f) out)
        (fiber-channel-close! ch)
        (test-equal 2 (fiber-channel-drain! ch out 5 5))
        (test-equal 40 (vector-ref out 5))
        (test-equal 50 (vector-ref out 6))
        (test-equal #!eof (fiber-channel-drain! ch out 0 4))))
    (list make-fiber-channel make-fiber-spsc-channel))

   ;; 6. Wait-free clamped fiber-channel-len & fiber-channel-empty?
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-channel-len 'bad) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-channel-empty? 'bad) #f)))
   (let ((ch0 (make-fiber-channel 0)))
     (test-equal 0 (fiber-channel-len ch0))
     (test-equal #t (fiber-channel-empty? ch0)))
   (for-each
    (lambda (make-ch)
      (let ((ch (make-ch 4)))
        (test-equal 0 (fiber-channel-len ch))
        (test-equal #t (fiber-channel-empty? ch))
        (fiber-send! ch 'a)
        (test-equal 1 (fiber-channel-len ch))
        (test-equal #f (fiber-channel-empty? ch))
        (fiber-send! ch 'b)
        (fiber-send! ch 'c)
        (fiber-send! ch 'd)
        (test-equal 4 (fiber-channel-len ch))
        (test-equal 'a (fiber-recv! ch))
        (test-equal 'b (fiber-recv! ch))
        (test-equal 2 (fiber-channel-len ch))
        (fiber-send! ch 'e)
        (test-equal 3 (fiber-channel-len ch))
        (fiber-channel-close! ch)
        (test-equal 3 (fiber-channel-len ch))
        (fiber-recv! ch)
        (fiber-recv! ch)
        (fiber-recv! ch)
        (test-equal 0 (fiber-channel-len ch))
        (test-equal #t (fiber-channel-empty? ch))))
    (list make-fiber-channel make-fiber-spsc-channel))

   ;; 7. Lock-Free Unbounded MPSC/MPMC Channel (fiber-unbounded-channel)
   (test-equal #f (fiber-unbounded-channel? 42))
   (test-equal #f (fiber-unbounded-channel? (make-fiber-channel 4)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-send! 'bad 1) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-try-recv! 'bad) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-recv! 'bad) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-recv-timeout! 'bad 0.1) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-recv-timeout! (make-fiber-unbounded-channel) -1) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-close! 'bad) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-closed? 'bad) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-len 'bad) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-empty? 'bad) #f)))

   ;; Multi-segment (>448) FIFO order, #f payload, len/empty?, post-close drain & idempotent close
   (let ((uch (make-fiber-unbounded-channel)))
     (test-equal #t (fiber-unbounded-channel? uch))
     (test-equal #f (fiber-unbounded-closed? uch))
     (test-equal 0 (fiber-unbounded-len uch))
     (test-equal #t (fiber-unbounded-empty? uch))
     (test-equal 'none (fiber-unbounded-try-recv! uch 'none))
     (test-equal #f (fiber-unbounded-try-recv! uch))
     (test-equal #t (fiber-unbounded-send! uch #f))
     (test-equal 1 (fiber-unbounded-len uch))
     (test-equal #f (fiber-unbounded-empty? uch))
     (test-equal #f (fiber-unbounded-try-recv! uch 'none))
     (test-equal 0 (fiber-unbounded-len uch))
     (let lp ((i 0))
       (if (fx< i 600)
           (begin
             (test-equal #t (fiber-unbounded-send! uch i))
             (lp (fx+ i 1)))))
     (test-equal 600 (fiber-unbounded-len uch))
     (fiber-unbounded-close! uch)
     (fiber-unbounded-close! uch)
     (test-equal #t (fiber-unbounded-closed? uch))
     (test-equal #f (fiber-unbounded-send! uch 'after-close))
     (test-equal 600 (fiber-unbounded-len uch))
     (let ((bad 0))
       (let lp ((i 0))
         (if (fx< i 600)
             (let ((v (fiber-unbounded-recv! uch)))
               (if (not (fx= v i)) (set! bad (fx+ bad 1)))
               (lp (fx+ i 1)))))
       (test-equal 0 bad))
     (test-equal 0 (fiber-unbounded-len uch))
     (test-equal #t (fiber-unbounded-empty? uch))
     (test-equal #!eof (fiber-unbounded-try-recv! uch 'none))
     (test-equal #!eof (fiber-unbounded-recv! uch))
     (test-equal #!eof (fiber-unbounded-recv-timeout! uch 1.0 'to)))

   ;; Timed receive: 0 timeout, short timeout + stale waiter cleanup, timely wake with #f payload
   (let ((uch (make-fiber-unbounded-channel)))
     (test-equal 'to0 (fiber-unbounded-recv-timeout! uch 0 'to0))
     (test-equal 'to5 (fiber-unbounded-recv-timeout! uch 0.005 'to5))
     (let ((got 'unset)
           (ready (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (set! got (fiber-unbounded-recv-timeout! uch 2.0 'never)))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (test-equal #t (fiber-unbounded-send! uch #f))))
       (test-equal #f got)))

   ;; 8-producer x 4-consumer MPMC SMP stress (4000 items across multiple segments)
   (let ((uch (make-fiber-unbounded-channel))
         (prod-done (make-atomic-fxbox 0))
         (rx-cnt (make-atomic-fxbox 0))
         (rx-sum (make-atomic-fxbox 0))
         (eof-cnt (make-atomic-fxbox 0)))
     (with-nursery
      (lambda (nu)
        (let plp ((p 0))
          (if (fx< p 8)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let lp ((i 0))
                     (if (fx< i 500)
                         (begin
                           (fiber-unbounded-send! uch (fx+ (fx* p 500) i))
                           (if (fx= (fxand i 63) 0) (fiber-yield))
                           (lp (fx+ i 1)))))
                   (if (fx= (fx+ (atomic-fxbox+/fetch! prod-done 1) 1) 8)
                       (fiber-unbounded-close! uch)))
                 nu)
                (plp (fx+ p 1)))))
        (let clp ((c 0))
          (if (fx< c 4)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let lp ()
                     (let ((v (fiber-unbounded-recv! uch)))
                       (if (eof-object? v)
                           (atomic-fxbox+/fetch! eof-cnt 1)
                           (begin
                             (atomic-fxbox+/fetch! rx-cnt 1)
                             (atomic-fxbox+/fetch! rx-sum v)
                             (lp))))))
                 nu)
                (clp (fx+ c 1)))))))
     (test-equal 4000 (atomic-fxbox-ref rx-cnt))
     ;; sum_{k=0}^{3999} k = 3999 * 4000 / 2 = 7998000
     (test-equal 7998000 (atomic-fxbox-ref rx-sum))
     (test-equal 4 (atomic-fxbox-ref eof-cnt))
     (test-equal 0 (fiber-unbounded-len uch)))

   ;; Concurrent in-flight send! + close! + 4-receiver drain stress (zero lost items, zero premature EOF)
   (let ((mismatches 0))
     (let rlp ((round 0))
       (if (fx< round 40)
           (let ((uch (make-fiber-unbounded-channel))
                 (admitted (make-atomic-fxbox 0))
                 (received (make-atomic-fxbox 0))
                 (eof-seen (make-atomic-fxbox 0)))
             (with-nursery
              (lambda (nu)
                (let plp ((p 0))
                  (if (fx< p 4)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (let lp ((i 0))
                             (if (fx< i 40)
                                 (if (fiber-unbounded-send! uch i)
                                     (begin
                                       (atomic-fxbox+/fetch! admitted 1)
                                       (lp (fx+ i 1)))))))
                         nu)
                        (plp (fx+ p 1)))))
                (fiber-spawn
                 (lambda ()
                   (if (fx= (fxand round 1) 0) (fiber-yield))
                   (fiber-unbounded-close! uch))
                 nu)
                (let clp ((c 0))
                  (if (fx< c 4)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (let lp ()
                             (let ((v (fiber-unbounded-recv! uch)))
                               (if (eof-object? v)
                                   (atomic-fxbox+/fetch! eof-seen 1)
                                   (begin
                                     (atomic-fxbox+/fetch! received 1)
                                     (lp))))))
                         nu)
                        (clp (fx+ c 1)))))))
             (if (or (not (fx= (atomic-fxbox-ref admitted) (atomic-fxbox-ref received)))
                     (not (fx= (atomic-fxbox-ref eof-seen) 4))
                     (not (fx= (fiber-unbounded-len uch) 0)))
                 (set! mismatches (fx+ mismatches 1)))
             (rlp (fx+ round 1)))))
     (test-equal 0 mismatches))

   ;; 8. Batched Lock-Free Unbounded Channels (send-batch! / try-recv-batch! / drain!)
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-send-batch! 'bad (make-vector 2)) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-send-batch! (make-fiber-unbounded-channel) 'bad) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-send-batch! (make-fiber-unbounded-channel) (make-vector 2) 1 5) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-try-recv-batch! 'bad (make-vector 2)) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-drain! 'bad (make-vector 2)) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-drain! (make-fiber-unbounded-channel) (make-vector 2) 1 5) #f)))

   (let* ((uch (make-fiber-unbounded-channel))
          (src (make-vector 520 #f))
          (dst (make-vector 300 'init)))
     (test-equal 0 (fiber-unbounded-send-batch! uch src 0 0))
     (test-equal 0 (fiber-unbounded-try-recv-batch! uch dst 0 10))
     (test-equal 0 (fiber-unbounded-drain! uch dst 0 0))
     ;; Populate 520 items (crossing 448-slot segment boundary) including #f payloads
     (let lp ((i 0))
       (if (fx< i 520)
           (begin
             (vector-set! src i (if (fx= (fxand i 7) 0) #f i))
             (lp (fx+ i 1)))))
     (test-equal 520 (fiber-unbounded-send-batch! uch src))
     (test-equal 520 (fiber-unbounded-len uch))
     (test-equal 200 (fiber-unbounded-try-recv-batch! uch dst 10 200))
     (test-equal 320 (fiber-unbounded-len uch))
     (test-equal #f (vector-ref dst 10))
     (test-equal 1 (vector-ref dst 11))
     (test-equal 199 (vector-ref dst 209))
     ;; Close and drain remaining 320 items in two chunks, then verify #!eof
     (fiber-unbounded-close! uch)
     (test-equal #f (fiber-unbounded-send-batch! uch src 0 4))
     (test-equal #f (fiber-unbounded-send-batch! uch src 0 0))
     (test-equal 300 (fiber-unbounded-drain! uch dst))
     ;; index 200 is a multiple of 8 -> stored #f payload; index 201 -> 201
     (test-equal #f (vector-ref dst 0))
     (test-equal 201 (vector-ref dst 1))
     (test-equal 499 (vector-ref dst 299))
     (test-equal 20 (fiber-unbounded-drain! uch dst 0 50))
     (test-equal 500 (vector-ref dst 0))
     (test-equal 519 (vector-ref dst 19))
     (test-equal 0 (fiber-unbounded-len uch))
     (test-equal #!eof (fiber-unbounded-try-recv-batch! uch dst 0 10))
     (test-equal #!eof (fiber-unbounded-drain! uch dst 0 10)))

   ;; 4-producer batch send x 4-consumer (2 batch + 2 blocking recv) SMP stress with close
   (let ((uch (make-fiber-unbounded-channel))
         (prod-done (make-atomic-fxbox 0))
         (rx-cnt (make-atomic-fxbox 0))
         (rx-sum (make-atomic-fxbox 0))
         (eof-cnt (make-atomic-fxbox 0)))
     (with-nursery
      (lambda (nu)
        (let plp ((p 0))
          (if (fx< p 4)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let ((sbuf (make-vector 25 0)))
                     (let blp ((b 0))
                       (if (fx< b 20)
                           (let ((base (fx+ (fx* p 500) (fx* b 25))))
                             (let flp ((j 0))
                               (if (fx< j 25)
                                   (begin (vector-set! sbuf j (fx+ base j)) (flp (fx+ j 1)))))
                             (fiber-unbounded-send-batch! uch sbuf)
                             (if (fx= (fxand b 3) 0) (fiber-yield))
                             (blp (fx+ b 1))))))
                   (if (fx= (fx+ (atomic-fxbox+/fetch! prod-done 1) 1) 4)
                       (fiber-unbounded-close! uch)))
                 nu)
                (plp (fx+ p 1)))))
        ;; 2 batch consumers + 2 blocking recv consumers
        (let clp ((c 0))
          (if (fx< c 4)
              (begin
                (fiber-spawn
                 (lambda ()
                   (if (fx< c 2)
                       (let ((rbuf (make-vector 32 #f)))
                         (let lp ()
                           (let ((k (fiber-unbounded-drain! uch rbuf)))
                             (cond
                               ((eof-object? k)
                                (atomic-fxbox+/fetch! eof-cnt 1))
                               ((fx= k 0)
                                (fiber-yield)
                                (lp))
                               (else
                                (let slp ((j 0) (acc 0))
                                  (if (fx< j k)
                                      (slp (fx+ j 1) (fx+ acc (vector-ref rbuf j)))
                                      (begin
                                        (atomic-fxbox+/fetch! rx-cnt k)
                                        (atomic-fxbox+/fetch! rx-sum acc))))
                                (lp))))))
                       (let lp ()
                         (let ((v (fiber-unbounded-recv! uch)))
                           (if (eof-object? v)
                               (atomic-fxbox+/fetch! eof-cnt 1)
                               (begin
                                 (atomic-fxbox+/fetch! rx-cnt 1)
                                 (atomic-fxbox+/fetch! rx-sum v)
                                 (lp)))))))
                 nu)
                (clp (fx+ c 1)))))))
     (test-equal 2000 (atomic-fxbox-ref rx-cnt))
     ;; sum_{k=0}^{1999} k = 1999 * 2000 / 2 = 1999000
     (test-equal 1999000 (atomic-fxbox-ref rx-sum))
     (test-equal 4 (atomic-fxbox-ref eof-cnt))
     (test-equal 0 (fiber-unbounded-len uch)))

   ;; 9. Fast-path timed bounded/unbuffered channels (fiber-send-timeout! & fiber-recv-timeout!)
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-timeout! 'bad 1 0.1) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-recv-timeout! 'bad 0.1) #f)))
   (let ((ch (make-fiber-channel 1)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-timeout! ch 1 -1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-recv-timeout! ch -1) #f)))
     (test-equal 'to-r0 (fiber-recv-timeout! ch 0 'to-r0))
     (test-equal 'to-r5 (fiber-recv-timeout! ch 0.005 'to-r5))
     (test-equal #t (fiber-send-timeout! ch #f 0 'to-s))
     (test-equal 'to-s0 (fiber-send-timeout! ch 'full 0 'to-s0))
     (test-equal 'to-s5 (fiber-send-timeout! ch 'full 0.005 'to-s5))
     (test-equal #f (fiber-recv-timeout! ch 0 'to-r))
     ;; Timely wakeup on parked recv-timeout! & send-timeout!
     (let ((got 'unset)
           (ready (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (set! got (fiber-recv-timeout! ch 2.0 'to-never)))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (fiber-send! ch 321)))
       (test-equal 321 got))
     ;; Parked send-timeout! on full channel wakes IMMEDIATELY and raises when channel closes!
     (fiber-send! ch 'fill)
     (let ((t0 (real-time))
           (err? #f)
           (ready (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (set! err?
                   (with-exception-catcher
                    (lambda (e) #t)
                    (lambda () (fiber-send-timeout! ch 'late 5.0 'to) #f))))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (fiber-channel-close! ch)))
       (test-equal #t err?)
       (test-assert (< (- (real-time) t0) 0.5))
       (test-equal 'fill (fiber-recv-timeout! ch 1.0 'to))
       (test-equal #!eof (fiber-recv-timeout! ch 1.0 'to))))

   ;; Unbuffered (cap=0) + SPSC timed send/recv handoff
   (for-each
    (lambda (ch)
      (let ((got 'unset)
            (sent 'unset))
        (with-nursery
         (lambda (nu)
           (fiber-spawn (lambda () (set! sent (fiber-send-timeout! ch 88 2.0 'to-s))) nu)
           (fiber-spawn (lambda () (set! got (fiber-recv-timeout! ch 2.0 'to-r))) nu)))
        (test-equal #t sent)
        (test-equal 88 got)))
    (list (make-fiber-channel 0) (make-fiber-spsc-channel 2)))

   ;; Blocking & timed batched unbounded receive (`fiber-unbounded-recv-batch!`
   ;; and `fiber-unbounded-recv-batch-timeout!`)
   (let ((ch (make-fiber-unbounded-channel))
         (buf (make-vector 8 'init)))
     ;; Argument validation
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-recv-batch! 'bad buf) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-recv-batch! ch 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-recv-batch! ch buf 9 1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-recv-batch-timeout! 'bad buf 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-recv-batch-timeout! ch 'bad 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-unbounded-recv-batch-timeout! ch buf -0.5) #f)))
     ;; Zero-length slice returns 0 while open
     (test-equal 0 (fiber-unbounded-recv-batch! ch buf 0 0))
     (test-equal 0 (fiber-unbounded-recv-batch-timeout! ch buf 0.1 'to 0 0))
     ;; Zero and short timeout on empty channel
     (test-equal 'to0 (fiber-unbounded-recv-batch-timeout! ch buf 0 'to0))
     (test-equal 'to5 (fiber-unbounded-recv-batch-timeout! ch buf 0.005 'to5))
     ;; Fast-path batch receive with offset + #f and #!eof user payloads
     (fiber-unbounded-send-batch! ch (vector #f #!eof 'x 'y))
     (test-equal 3 (fiber-unbounded-recv-batch! ch buf 2 3))
     (test-equal #f (vector-ref buf 2))
     (test-equal #!eof (vector-ref buf 3))
     (test-equal 'x (vector-ref buf 4))
     (test-equal 1 (fiber-unbounded-recv-batch-timeout! ch buf 0.1 'to 5 3))
     (test-equal 'y (vector-ref buf 5))
     ;; Blocking park -> producer batch send wakes -> drains batch
     (let ((got 0)
           (ready (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (set! got (fiber-unbounded-recv-batch! ch buf 0 4)))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (fiber-unbounded-send-batch! ch (vector 10 20 30))))
       (test-equal 3 got)
       (test-equal 10 (vector-ref buf 0))
       (test-equal 20 (vector-ref buf 1))
       (test-equal 30 (vector-ref buf 2)))
     ;; Timed park -> producer batch send wakes before deadline
     (let ((got 'unset)
           (ready (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (set! got (fiber-unbounded-recv-batch-timeout! ch buf 2.0 'to-never 0 4)))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (fiber-unbounded-send-batch! ch (vector 40 50))))
       (test-equal 2 got)
       (test-equal 40 (vector-ref buf 0))
       (test-equal 50 (vector-ref buf 1)))
     ;; Close wakes parked timed batch receiver with #!eof
     (let ((eof-res 'unset)
           (ready (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (set! eof-res (fiber-unbounded-recv-batch-timeout! ch buf 2.0 'to-never 0 4)))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (fiber-unbounded-close! ch)))
       (test-equal #!eof eof-res)
       (test-equal #!eof (fiber-unbounded-recv-batch! ch buf 0 0))
       (test-equal #!eof (fiber-unbounded-recv-batch-timeout! ch buf 0.1 'to 0 0))))

   ;; SMP MPMC batched unbounded conservation stress: 4 producers x 100 items vs
   ;; 4 consumers using blocking & timed recv-batch!
   (let ((ch (make-fiber-unbounded-channel))
         (total-count (make-atomic-fxbox 0))
         (total-sum (make-atomic-fxbox 0))
         (prod-done (make-fiber-latch 4)))
     (with-nursery
      (lambda (nu)
        (let plp ((p 0))
          (if (fx< p 4)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let ((batch (make-vector 10 0)))
                     (let blp ((b 0))
                       (if (fx< b 10)
                           (begin
                             (let flp ((k 0))
                               (if (fx< k 10)
                                   (begin
                                     (vector-set! batch k (fx+ 1 (fx+ (fx* b 10) k)))
                                     (flp (fx+ k 1)))))
                             (fiber-unbounded-send-batch! ch batch)
                             (blp (fx+ b 1)))))
                     (fiber-latch-count-down! prod-done 1)))
                 nu)
                (plp (fx+ p 1)))))
        (fiber-spawn
         (lambda ()
           (fiber-latch-wait! prod-done)
           (fiber-unbounded-close! ch))
         nu)
        (let clp ((c 0))
          (if (fx< c 4)
              (let ((cid c))
                (fiber-spawn
                 (lambda ()
                   (let ((rbuf (make-vector 16 0)))
                     (let rlp ()
                       (let ((n (if (fx= (fxand cid 1) 0)
                                    (fiber-unbounded-recv-batch! ch rbuf)
                                    (fiber-unbounded-recv-batch-timeout! ch rbuf 2.0 'to))))
                         (cond
                           ((eof-object? n) #!void)
                           ((eq? n 'to) (rlp))
                           (else
                            (let slp ((i 0) (acc 0))
                              (if (fx< i n)
                                  (slp (fx+ i 1) (fx+ acc (vector-ref rbuf i)))
                                  (begin
                                    (atomic-fxbox+/fetch! total-count n)
                                    (atomic-fxbox+/fetch! total-sum acc))))
                            (rlp)))))))
                 nu)
                (clp (fx+ c 1)))))))
     (test-equal 400 (atomic-fxbox-ref total-count))
     (test-equal (* 4 5050) (atomic-fxbox-ref total-sum)))

   ;; Deadline-bounded batched bounded/SPSC/unbuffered channel ops
   ;; (`fiber-send-batch-timeout!` and `fiber-recv-batch-timeout!`)
   (let ((ch (make-fiber-channel 2))
         (sv (vector 10 #f 30 40 50))
         (rv (make-vector 8 'init)))
     ;; Argument validation
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-batch-timeout! 'bad sv 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-batch-timeout! ch 'bad 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-batch-timeout! ch sv -0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-batch-timeout! ch sv 0.1 6 1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-recv-batch-timeout! 'bad rv 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-recv-batch-timeout! ch 'bad 0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-recv-batch-timeout! ch rv -0.1) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-recv-batch-timeout! ch rv 0.1 'to 9 1) #f)))
     ;; Zero-length slices & empty timeout
     (test-equal 0 (fiber-send-batch-timeout! ch sv 0.1 0 0))
     (test-equal 0 (fiber-recv-batch-timeout! ch rv 0.1 'to 0 0))
     (test-equal 'to0 (fiber-recv-batch-timeout! ch rv 0 'to0))
     (test-equal 'to5 (fiber-recv-batch-timeout! ch rv 0.005 'to5))
     ;; Partial-progress send timeout on cap=2: sends exactly 2 of 5 then times out
     (test-equal 2 (fiber-send-batch-timeout! ch sv 0.005 0 5))
     ;; Fast-path batch recv drains both (including #f payload!) at offset 2
     (test-equal 2 (fiber-recv-batch-timeout! ch rv 0.1 'to 2 4))
     (test-equal 10 (vector-ref rv 2))
     (test-equal #f (vector-ref rv 3))
     ;; Send remaining tail [2..5) across consumer wakeups
     (let ((sent-tail 0)
           (got-all '()))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (set! sent-tail (fiber-send-batch-timeout! ch sv 2.0 2 3)))
           nu)
          (fiber-spawn
           (lambda ()
             (let lp ((acc '()) (need 3))
               (if (fx> need 0)
                   (let ((n (fiber-recv-batch-timeout! ch rv 2.0 'to 0 need)))
                     (let cp ((i 0) (a acc))
                       (if (fx< i n)
                           (cp (fx+ i 1) (cons (vector-ref rv i) a))
                           (lp a (fx- need n)))))
                   (set! got-all (reverse acc)))))
           nu)))
       (test-equal 3 sent-tail)
       (test-equal '(30 40 50) got-all))
     ;; Close with 1 buffered item: recv drains item first, then #!eof; send raises
     (test-equal 1 (fiber-send-batch-timeout! ch (vector 'last) 0.1))
     (fiber-channel-close! ch)
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-send-batch-timeout! ch (vector 'x) 0.1) #f)))
     (test-equal 1 (fiber-recv-batch-timeout! ch rv 0.1 'to 0 4))
     (test-equal 'last (vector-ref rv 0))
     (test-equal #!eof (fiber-recv-batch-timeout! ch rv 0.1 'to 0 4))
     (test-equal #!eof (fiber-recv-batch-timeout! ch rv 0.1 'to 0 0)))

   ;; Unbuffered (cap=0) & SPSC timed batch send/recv handoff
   (for-each
    (lambda (ch)
      (let ((sv (vector 1 2 3 4))
            (rv (make-vector 4 0))
            (sent 0)
            (recvd 0))
        (with-nursery
         (lambda (nu)
           (fiber-spawn
            (lambda ()
              (set! sent (fiber-send-batch-timeout! ch sv 2.0)))
            nu)
           (fiber-spawn
            (lambda ()
              (let lp ((off 0))
                (if (fx< off 4)
                    (let ((n (fiber-recv-batch-timeout! ch rv 2.0 'to off (fx- 4 off))))
                      (if (fixnum? n)
                          (lp (fx+ off n))))
                    (set! recvd off))))
            nu)))
        (test-equal 4 sent)
        (test-equal 4 recvd)
        (test-equal '#(1 2 3 4) rv)))
    (list (make-fiber-channel 0) (make-fiber-spsc-channel 4)))

   ;; SMP MPMC bounded batch-timeout conservation stress (400 items across cap=8)
   (let ((ch (make-fiber-channel 8))
         (total-count (make-atomic-fxbox 0))
         (total-sum (make-atomic-fxbox 0))
         (prod-done (make-fiber-latch 2)))
     (with-nursery
      (lambda (nu)
        (let plp ((p 0))
          (if (fx< p 2)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let ((batch (make-vector 20 0)))
                     (let blp ((b 0))
                       (if (fx< b 10)
                           (begin
                             (let flp ((k 0))
                               (if (fx< k 20)
                                   (begin
                                     (vector-set! batch k (fx+ 1 (fx+ (fx* b 20) k)))
                                     (flp (fx+ k 1)))))
                             (let slp ((off 0))
                               (if (fx< off 20)
                                   (let ((n (fiber-send-batch-timeout! ch batch 2.0 off (fx- 20 off))))
                                     (slp (fx+ off n)))))
                             (blp (fx+ b 1)))))
                     (fiber-latch-count-down! prod-done 1)))
                 nu)
                (plp (fx+ p 1)))))
        (fiber-spawn
         (lambda ()
           (fiber-latch-wait! prod-done)
           (fiber-channel-close! ch))
         nu)
        (let clp ((c 0))
          (if (fx< c 2)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let ((rbuf (make-vector 16 0)))
                     (let rlp ()
                       (let ((n (fiber-recv-batch-timeout! ch rbuf 2.0 'to)))
                         (cond
                           ((eof-object? n) #!void)
                           ((eq? n 'to) (rlp))
                           (else
                            (let slp ((i 0) (acc 0))
                              (if (fx< i n)
                                  (slp (fx+ i 1) (fx+ acc (vector-ref rbuf i)))
                                  (begin
                                    (atomic-fxbox+/fetch! total-count n)
                                    (atomic-fxbox+/fetch! total-sum acc))))
                            (rlp)))))))
                 nu)
                (clp (fx+ c 1)))))))
     (test-equal 400 (atomic-fxbox-ref total-count))
     (test-equal (* 2 20100) (atomic-fxbox-ref total-sum)))))

;;;============================================================================

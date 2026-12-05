;;;============================================================================

;;; File: "pubsub.scm"

;;; (gambit fiber) — Watch, Broadcast, Cancel-Token & Channel Stress Tests

;;;============================================================================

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


;; Hierarchical cooperative cancellation token tree (fiber-cancel-token):
;; validation, multi-level parent->child cascade, strict child isolation,
;; pre-cancelled child creation, fiber-select composition, timeout wait, and
;; concurrent root cancel vs child creation across P cores.
(test-assert (not (fiber-cancel-token? 42)))
(test-error (fiber-cancel-token-child 42))
(test-error (fiber-cancel-token-cancelled? 42))
(test-error (fiber-cancel-token-channel 42))
(test-error (fiber-cancel-token-cancel! 42))
(test-error (fiber-cancel-token-wait! 42))
(test-error (fiber-cancel-token-wait! (make-fiber-cancel-token) -1))
(test-error (fiber-cancel-token-wait! (make-fiber-cancel-token) 'bad))

(run-fibers
 (lambda ()
   ;; Multi-level cascade + child isolation
   (let* ((root (make-fiber-cancel-token))
          (c1 (fiber-cancel-token-child root))
          (c2 (fiber-cancel-token-child root))
          (g1 (fiber-cancel-token-child c1))
          (g2 (fiber-cancel-token-child c2)))
     (test-assert (fiber-cancel-token? root))
     (test-assert (not (fiber-cancel-token-cancelled? root)))
     (test-assert (not (fiber-cancel-token-cancelled? g1)))
     (test-equal 'still-live (fiber-cancel-token-wait! root 0.005 'still-live))

     ;; Cancelling c1 cascades to g1, NEVER affects root, c2, or g2
     (fiber-cancel-token-cancel! c1)
     (test-assert (fiber-cancel-token-cancelled? c1))
     (test-assert (fiber-cancel-token-cancelled? g1))
     (test-assert (not (fiber-cancel-token-cancelled? root)))
     (test-assert (not (fiber-cancel-token-cancelled? c2)))
     (test-assert (not (fiber-cancel-token-cancelled? g2)))
     (test-assert (fiber-channel-closed? (fiber-cancel-token-channel g1)))

     ;; Child spawned from an already-cancelled parent starts cancelled
     (let ((late (fiber-cancel-token-child c1)))
       (test-assert (fiber-cancel-token-cancelled? late))
       (test-equal #t (fiber-cancel-token-wait! late 0.01 'bad))
       (test-assert (fiber-channel-closed? (fiber-cancel-token-channel late))))

     ;; Cancelling root cascades to c2 and g2 + wakes fiber-select waiter
     (let ((select-woke (make-atomic-fxbox 0))
           (dummy (make-fiber-channel 1)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (let ((ch (fiber-cancel-token-channel g2)))
               (fiber-select
                 (recv: dummy (_) #f)
                 (recv: ch (_) (atomic-fxbox+/fetch! select-woke 1)))))
           nu)
          (fiber-spawn
           (lambda ()
             (fiber-sleep! 0.005)
             (fiber-cancel-token-cancel! root)
             ;; Idempotent double-cancel
             (fiber-cancel-token-cancel! root))
           nu)))
       (test-equal 1 (atomic-fxbox-ref select-woke))
       (test-assert (fiber-cancel-token-cancelled? root))
       (test-assert (fiber-cancel-token-cancelled? c2))
       (test-assert (fiber-cancel-token-cancelled? g2))))

   ;; Concurrent root cancel vs 32 child creations: zero orphaned uncancelled child
   (let ((all-cancelled (make-atomic-fxbox 0)))
     (let rloop ((round 0))
       (if (fx< round 8)
           (let ((root (make-fiber-cancel-token))
                 (kids (make-vector 32 #f)))
             (with-nursery
              (lambda (nu)
                (fiber-spawn
                 (lambda ()
                   (fiber-yield)
                   (fiber-cancel-token-cancel! root))
                 nu)
                (let kloop ((i 0))
                  (if (fx< i 32)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (vector-set! kids i (fiber-cancel-token-child root)))
                         nu)
                        (kloop (fx+ i 1)))))))
             (let chk ((i 0) (ok 0))
               (if (fx< i 32)
                   (chk (fx+ i 1)
                        (if (fiber-cancel-token-cancelled? (vector-ref kids i))
                            (fx+ ok 1)
                            ok))
                   (atomic-fxbox+/fetch! all-cancelled ok)))
             (rloop (fx+ round 1)))))
     (test-equal 256 (atomic-fxbox-ref all-cancelled)))

   ;; High-contention mixed single/batch MPMC channel + waiter-bit stress
   (let* ((ch (make-fiber-channel 4))
          (nprod 8)
          (per-prod 128)
          (total (fx* nprod per-prod))
          (got-cnt (make-atomic-fxbox 0))
          (got-sum (make-atomic-fxbox 0))
          (expected-sum (fxquotient (fx* total (fx- total 1)) 2)))
     (with-nursery
      (lambda (nu)
        ;; 4 batched producers + 4 single-item producers
        (let ploop ((p 0))
          (if (fx< p nprod)
              (begin
                (fiber-spawn
                 (lambda ()
                   (let ((base (fx* p per-prod)))
                     (if (fx= (fxand p 1) 0)
                         (let ((sbuf (make-vector 8 0)))
                           (let lp ((i 0))
                             (if (fx< i per-prod)
                                 (begin
                                   (let fill ((j 0))
                                     (if (fx< j 8)
                                         (begin
                                           (vector-set! sbuf j (fx+ base (fx+ i j)))
                                           (fill (fx+ j 1)))))
                                   (fiber-send-batch! ch sbuf 0 8)
                                   (lp (fx+ i 8))))))
                         (let lp ((i 0))
                           (if (fx< i per-prod)
                               (begin
                                 (fiber-send! ch (fx+ base i))
                                 (lp (fx+ i 1))))))))
                 nu)
                (ploop (fx+ p 1)))))
        ;; 4 batched consumers + 4 single-item consumers
        (let cloop ((c 0))
          (if (fx< c 8)
              (begin
                (fiber-spawn
                 (lambda ()
                   (if (fx= (fxand c 1) 0)
                       (let ((rbuf (make-vector 8 #f)))
                         (let lp ()
                           (if (fx< (atomic-fxbox-ref got-cnt) total)
                               (let ((k (fiber-recv-batch! ch rbuf 0 8)))
                                 (if (not (eof-object? k))
                                     (let sum ((j 0) (s 0))
                                       (if (fx< j k)
                                           (sum (fx+ j 1) (fx+ s (vector-ref rbuf j)))
                                           (begin
                                             (atomic-fxbox+/fetch! got-sum s)
                                             (let ((now (atomic-fxbox+/fetch! got-cnt k)))
                                               (if (fx= (fx+ now k) total)
                                                   (fiber-channel-close! ch)))
                                             (lp)))))))))
                       (let lp ()
                         (let ((v (fiber-recv! ch)))
                           (if (not (eof-object? v))
                               (begin
                                 (atomic-fxbox+/fetch! got-sum v)
                                 (let ((now (atomic-fxbox+/fetch! got-cnt 1)))
                                   (if (fx= (fx+ now 1) total)
                                       (fiber-channel-close! ch)))
                                 (lp)))))))
                 nu)
                (cloop (fx+ c 1)))))))
     (test-equal total (atomic-fxbox-ref got-cnt))
     (test-equal expected-sum (atomic-fxbox-ref got-sum))
     (test-assert (fiber-channel-closed? ch)))

   ;; Wait-free atomic snapshot fiber-watch: has-changed?, zero torn reads + GC stress
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-has-changed? 'bad) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-len 'bad) #f)))
   (let* ((w (make-fiber-watch (cons 0 0)))
          (rx (fiber-watch-subscribe w)))
     (test-equal #f (fiber-watch-has-changed? rx))
     (test-equal #f (fiber-watch-changed! rx 0))
     (fiber-watch-send! w (cons 1 10))
     (test-equal #t (fiber-watch-has-changed? rx))
     (test-equal #t (fiber-watch-changed! rx 0))
     (test-equal '(1 . 10) (fiber-watch-borrow rx))
     (test-equal #f (fiber-watch-has-changed? rx))
     ;; Concurrent SMP wait-free snapshot reader/writer stress with mid-loop GC
     (let ((torn (make-atomic-fxbox 0))
           (reads (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (let lp ((i 2))
               (if (fx<= i 300)
                   (begin
                     (fiber-watch-send! w (cons i (fx* i 10)))
                     (if (fx= (fxand i 63) 0) (##gc))
                     (if (fx= (fxand i 15) 0) (fiber-yield))
                     (lp (fx+ i 1)))))
             (fiber-watch-close! w))
           nu)
          (let rlp ((r 0))
            (if (fx< r 6)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (let ((sub (fiber-watch-subscribe w)))
                       (let lp ()
                         (let ((p (fiber-watch-ref w)))
                           (if (not (fx= (cdr p) (fx* (car p) 10)))
                               (atomic-fxbox+/fetch! torn 1)))
                         (atomic-fxbox+/fetch! reads 1)
                         (let ((ev (fiber-watch-changed! sub)))
                           (if (eq? ev #t)
                               (let ((b (fiber-watch-borrow sub)))
                                 (if (not (fx= (cdr b) (fx* (car b) 10)))
                                     (atomic-fxbox+/fetch! torn 1))
                                 (lp)))))))
                   nu)
                  (rlp (fx+ r 1)))))))
       (test-equal 0 (atomic-fxbox-ref torn))
       (test-equal #t (fx>= (atomic-fxbox-ref reads) 6))
       (test-equal 300 (fiber-watch-version w))
       (test-equal '(300 . 3000) (fiber-watch-ref w))
       (test-equal #t (fiber-watch-closed? w))))

   ;; Power-of-2 bitmask fiber-broadcast with non-pow2 logical cap=3 & wait-free len
   (let* ((bc (make-fiber-broadcast 3))
          (s1 (fiber-broadcast-subscribe bc))
          (s2 (fiber-broadcast-subscribe bc)))
     (test-equal 0 (fiber-broadcast-len s1))
     (test-equal 'empty (fiber-broadcast-try-recv! s1 'empty))
     (let lp ((i 0))
       (if (fx< i 5)
           (begin
             (fiber-broadcast-send! bc i)
             (lp (fx+ i 1)))))
     ;; Logical cap=3 clamps unread window to [2, 3, 4] (lagged=2, len=3, zero ring aliasing!)
     (test-equal 3 (fiber-broadcast-len s1))
     (test-equal 2 (fiber-broadcast-try-recv! s1 'empty))
     (test-equal 2 (fiber-broadcast-lagged-count s1))
     (test-equal 2 (fiber-broadcast-len s1))
     (test-equal 3 (fiber-broadcast-recv! s1))
     (test-equal 4 (fiber-broadcast-recv! s1))
     (test-equal 0 (fiber-broadcast-len s1))
     ;; Concurrent waiter-gated wake + close on s2 (deterministic gate after draining [2,3,4])
     (let ((got '())
           (drained3 (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (let lp ((n 0))
               (let ((v (fiber-broadcast-recv! s2)))
                 (if (not (eof-object? v))
                     (begin
                       (set! got (cons v got))
                       (if (fx= n 2) (fiber-oneshot-send! drained3 #t))
                       (lp (fx+ n 1)))))))
           nu)
          (fiber-oneshot-recv! drained3)
          (fiber-yield)
          (fiber-broadcast-send! bc 5)
          (fiber-broadcast-send! bc 6)
          (fiber-broadcast-close! bc)))
       (test-equal #t (fiber-broadcast-closed? bc))
       (test-equal '(2 3 4 5 6) (reverse got))))

   ;; Direct single-waiter zero-channel fiber-cancel-token, late channel close,
   ;; zero-timeout fast return, idempotent re-cancel, and 6-waiter broadcast
   (let ((tok (make-fiber-cancel-token))
         (woken #f)
         (started (make-fiber-oneshot)))
     (test-equal 'to (fiber-cancel-token-wait! tok 0 'to))
     (with-nursery
      (lambda (nu)
        (fiber-spawn
         (lambda ()
           (fiber-oneshot-send! started #t)
           (set! woken (fiber-cancel-token-wait! tok)))
         nu)
        (fiber-oneshot-recv! started)
        (fiber-yield)
        (fiber-cancel-token-cancel! tok)
        (fiber-cancel-token-cancel! tok)))
     (test-equal #t woken)
     (test-equal #t (fiber-cancel-token-cancelled? tok))
     (test-equal #t (fiber-cancel-token-wait! tok 0 'to))
     ;; Late materialization of done-ch after single-waiter cancel is immediately closed
     (let ((ch (fiber-cancel-token-channel tok)))
       (test-equal #t (fiber-channel-closed? ch))
       (test-equal 'done (fiber-select (recv: ch (_) 'done) (default: 'open)))))

   ;; Multi-waiter broadcast on cancel-token (1st parks directly, 2..6 share done-ch)
   (let ((tok (make-fiber-cancel-token))
         (woken (make-atomic-fxbox 0))
         (ready (make-atomic-fxbox 0)))
     (with-nursery
      (lambda (nu)
        (let lp ((i 0))
          (if (fx< i 6)
              (begin
                (fiber-spawn
                 (lambda ()
                   (atomic-fxbox+/fetch! ready 1)
                   (if (eq? (fiber-cancel-token-wait! tok) #t)
                       (atomic-fxbox+/fetch! woken 1)))
                 nu)
                (lp (fx+ i 1)))))
        (let spin ()
          (if (fx< (atomic-fxbox-ref ready) 6)
              (begin (fiber-yield) (spin))))
        (fiber-yield)
        (fiber-cancel-token-cancel! tok)))
     (test-equal 6 (atomic-fxbox-ref woken)))

   ;; Direct zero-channel timed fiber-cancel-token-wait!: sequential timeout stale-waiter
   ;; cleanup + parent cascade wake + 6-waiter mixed timed/untimed broadcast
   (let* ((parent (make-fiber-cancel-token))
          (child (fiber-cancel-token-child parent)))
     (test-equal 'to1 (fiber-cancel-token-wait! child 0.002 'to1))
     (test-equal 'to2 (fiber-cancel-token-wait! child 0.002 'to2))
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
                     (let ((r (if (fx= (fxand i 1) 0)
                                  (fiber-cancel-token-wait! child 2.0 'to-never)
                                  (fiber-cancel-token-wait! child))))
                       (if (eq? r #t)
                           (atomic-fxbox+/fetch! woken 1))))
                   nu)
                  (lp (fx+ i 1)))))
          (let spin ()
            (if (fx< (atomic-fxbox-ref ready) 6)
                (begin (fiber-yield) (spin))))
          (fiber-yield)
          (fiber-cancel-token-cancel! parent)))
       (test-equal 6 (atomic-fxbox-ref woken))))

   ;; Scoped cooperative cancellation deadline (`with-fiber-cancel-timeout`)
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-cancel-timeout -1 (lambda (t) t)) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-cancel-timeout 0.1 'not-proc) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-cancel-timeout 0.1 (lambda (t) t) 'bad-parent) #f)))

   ;; 1. Zero-second deadline cancels token immediately
   (test-equal #t
               (with-fiber-cancel-timeout 0 (lambda (tok) (fiber-cancel-token-cancelled? tok))))

   ;; 2. Normal early exit preserves multiple values & disarms timer cleanly
   (let ((escaped-tok #f))
     (call-with-values
      (lambda ()
        (with-fiber-cancel-timeout
         0.02
         (lambda (tok)
           (set! escaped-tok tok)
           (values 'ok 42))))
      (lambda (a b)
        (test-equal 'ok a)
        (test-equal 42 b)))
     (fiber-sleep! 0.03)
     (test-equal #f (fiber-cancel-token-cancelled? escaped-tok)))

   ;; 3. Deadline expiration cancels scoped token & wakes waiters without cancelling parent
   (let ((parent (make-fiber-cancel-token)))
     (test-equal 'expired
                 (with-fiber-cancel-timeout
                  0.01
                  (lambda (tok)
                    (test-equal #f (fiber-cancel-token-cancelled? tok))
                    (fiber-cancel-token-wait! tok)
                    (test-equal #t (fiber-cancel-token-cancelled? tok))
                    'expired)
                  parent))
     (test-equal #f (fiber-cancel-token-cancelled? parent)))

   ;; 4. Parent cancelled mid-scope cascades immediately to scoped token & wakes waiter
   (let ((parent (make-fiber-cancel-token))
         (ready (make-fiber-oneshot))
         (res 'unset))
     (with-nursery
      (lambda (nu)
        (fiber-spawn
         (lambda ()
           (set! res
                 (with-fiber-cancel-timeout
                  5.0
                  (lambda (tok)
                    (fiber-oneshot-send! ready #t)
                    (fiber-cancel-token-wait! tok)
                    'parent-cascaded)
                  parent)))
         nu)
        (fiber-oneshot-recv! ready)
        (fiber-yield)
        (fiber-cancel-token-cancel! parent)))
     (test-equal 'parent-cascaded res)
     ;; Already-cancelled parent yields cancelled token immediately (zero delay)
     (test-equal #t
                 (with-fiber-cancel-timeout
                  5.0
                  (lambda (tok) (fiber-cancel-token-cancelled? tok))
                  parent)))

   ;; 5. Exception unwinds cleanly, disarms timer, and detaches from long-lived parent
   (let ((parent (make-fiber-cancel-token))
         (escaped #f))
     (test-equal 'boom
                 (with-exception-catcher
                  (lambda (e) e)
                  (lambda ()
                    (with-fiber-cancel-timeout
                     0.02
                     (lambda (tok)
                       (set! escaped tok)
                       (raise 'boom))
                     parent))))
     (fiber-sleep! 0.03)
     (test-equal #f (fiber-cancel-token-cancelled? escaped))
     ;; 200 sequential scopes against one long-lived parent leave parent clean & responsive
     (let lp ((i 0))
       (if (fx< i 200)
           (begin
             (test-equal i
                         (with-fiber-cancel-timeout
                          5.0
                          (lambda (tok)
                            (if (fiber-cancel-token-cancelled? tok) -1 i))
                          parent))
             (lp (fx+ i 1)))))
     (test-equal #f (fiber-cancel-token-cancelled? parent)))

   ;; 6. Reactive watch predicate await (`fiber-watch-wait-for!`) & `fiber-watch-borrow-and-update`
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-borrow-and-update 'bad) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-wait-for! 'bad number?) #f)))
   (let* ((w (make-fiber-watch 0))
          (rx (fiber-watch-subscribe w)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-wait-for! rx 'not-proc) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-wait-for! rx number? -1) #f)))
     ;; Immediate fast match on initial value (zero lock)
     (test-equal 0 (fiber-watch-wait-for! rx (lambda (v) (fx= v 0))))
     ;; borrow-and-update advances seen & refreshes borrow
     (fiber-watch-send! w 10)
     (test-equal #t (fiber-watch-has-changed? rx))
     (test-equal 10 (fiber-watch-borrow-and-update rx))
     (test-equal #f (fiber-watch-has-changed? rx))
     (test-equal 10 (fiber-watch-borrow rx))
     ;; Zero-timeout and short-timeout expiry when unmatched
     (test-equal 'to0 (fiber-watch-wait-for! rx (lambda (v) (fx>= v 20)) 0 'to0))
     (test-equal 'to-short (fiber-watch-wait-for! rx (lambda (v) (fx>= v 20)) 0.005 'to-short))
     ;; Concurrent transitions across non-matching intermediate values, plus re-entrant watch read inside pred!
     (let ((matched 'unset)
           (ready (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (set! matched
                   (fiber-watch-wait-for!
                    rx
                    (lambda (v)
                      ;; Re-entrant watch read inside predicate MUST NOT deadlock
                      (let ((_cur (fiber-watch-ref w)))
                        (and (integer? v) (fx>= v 25))))
                    2.0
                    'to-never)))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (fiber-watch-send! w 15)
          (fiber-yield)
          (fiber-watch-send! w 20)
          (fiber-yield)
          (fiber-watch-send! w 25)))
       (test-equal 25 matched)
       (test-equal 25 (fiber-watch-borrow rx)))
     ;; Predicate matching `#f` payload returns `#f` unambiguously vs sentinel timeout-val
     (fiber-watch-send! w #f)
     (test-equal #f (fiber-watch-wait-for! rx (lambda (v) (eq? v #f)) 1.0 'timed-out))
     ;; Exception thrown inside predicate unwinds cleanly without poisoning watch
     (test-equal 'pred-boom
                 (with-exception-catcher
                  (lambda (e) e)
                  (lambda ()
                    (fiber-watch-wait-for! rx (lambda (v) (raise 'pred-boom)) 1.0 'to))))
     ;; Final unseen matching value published right before close MUST still match (not EOF!)
     (fiber-watch-send! w 99)
     (fiber-watch-close! w)
     (test-equal 99 (fiber-watch-wait-for! rx (lambda (v) (and (integer? v) (fx= v 99))) 1.0 'to))
     ;; Closed watch with no matching value returns #!eof
     (test-equal #!eof (fiber-watch-wait-for! rx (lambda (v) (and (integer? v) (fx= v 100))) 1.0 'to)))

   ;; 7. Batched bounded broadcast pub/sub (`fiber-broadcast-send-batch!`,
   ;;    `fiber-broadcast-try-recv-batch!`, `fiber-broadcast-recv-batch!`)
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-send-batch! 'bad (vector 1)) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-try-recv-batch! 'bad (vector 1)) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-recv-batch! 'bad (vector 1)) #f)))
   (let* ((bc (make-fiber-broadcast 4))
          (sub-fast (fiber-broadcast-subscribe bc))
          (sub-slow (fiber-broadcast-subscribe bc))
          (out (make-vector 6 #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-send-batch! bc 'not-vec) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-send-batch! bc (vector 1 2) 1 5) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-try-recv-batch! sub-fast 'not-vec) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-recv-batch! sub-fast out 0 2 -1) #f)))
     ;; Empty wait-free try-recv-batch! & zero-len & timed 0-return
     (test-equal 0 (fiber-broadcast-try-recv-batch! sub-fast out))
     (test-equal 0 (fiber-broadcast-recv-batch! sub-fast out 0 0))
     (test-equal 0 (fiber-broadcast-recv-batch! sub-fast out 0 4 0))
     (test-equal 0 (fiber-broadcast-recv-batch! sub-fast out 0 4 0.005))
     ;; Batch send 3 items; sub-fast drains into sub-slice [1..4)
     (test-equal 3 (fiber-broadcast-send-batch! bc (vector 'a 'b 'c 'd 'e) 1 3))
     (test-equal 3 (fiber-broadcast-try-recv-batch! sub-fast out 1 4))
     (test-equal 'b (vector-ref out 1))
     (test-equal 'c (vector-ref out 2))
     (test-equal 'd (vector-ref out 3))
     (test-equal 0 (fiber-broadcast-lagged-count sub-fast))
     ;; Oversized batch send (6 items > cap=4) causes sub-slow to lag by 5 (total 9 sent, keeps last 4)
     (test-equal 6 (fiber-broadcast-send-batch! bc (vector 10 11 12 13 14 15)))
     (test-equal 4 (fiber-broadcast-try-recv-batch! sub-slow out 0 6))
     (test-equal 5 (fiber-broadcast-lagged-count sub-slow))
     (test-equal 12 (vector-ref out 0))
     (test-equal 13 (vector-ref out 1))
     (test-equal 14 (vector-ref out 2))
     (test-equal 15 (vector-ref out 3))
     ;; Blocking recv-batch! wakes on concurrent batch send and drains cleanly until EOF
     (let ((got-n 0)
           (got-eof #f)
           (ready (make-fiber-oneshot))
           (buf2 (make-vector 4 #f)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (set! got-n (fiber-broadcast-recv-batch! sub-slow buf2 0 4 2.0))
             (set! got-eof (fiber-broadcast-recv-batch! sub-slow buf2 0 4 2.0)))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (test-equal 2 (fiber-broadcast-send-batch! bc (vector 90 91)))
          (fiber-broadcast-close! bc)))
       (test-equal 2 got-n)
       (test-equal 90 (vector-ref buf2 0))
       (test-equal 91 (vector-ref buf2 1))
       (test-equal #!eof got-eof)
       ;; Post-close send-batch! raises
       (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-broadcast-send-batch! bc (vector 1)) #f)))))

   ;; Multi-subscriber SMP batched broadcast fan-out stress (4 subscribers x 4000 items, cap=4096)
   (let* ((n-subs 4)
          (total 4000)
          (bc (make-fiber-broadcast 4096))
          (subs (let mk ((i 0) (acc '()))
                  (if (fx= i n-subs) acc (mk (fx+ i 1) (cons (fiber-broadcast-subscribe bc) acc)))))
          (sums (make-vector n-subs 0))
          (counts (make-vector n-subs 0)))
     (with-nursery
      (lambda (nu)
        (let slp ((i 0) (ss subs))
          (if (pair? ss)
              (let ((idx i) (sub (car ss)))
                (fiber-spawn
                 (lambda ()
                   (let ((buf (make-vector 32 #f))
                         (s 0)
                         (c 0))
                     (let dlp ()
                       (let ((n (fiber-broadcast-recv-batch! sub buf 0 32)))
                         (if (eof-object? n)
                             (begin
                               (vector-set! sums idx s)
                               (vector-set! counts idx c))
                             (begin
                               (let acc ((j 0))
                                 (if (fx< j n)
                                     (begin
                                       (set! s (fx+ s (vector-ref buf j)))
                                       (acc (fx+ j 1)))))
                               (set! c (fx+ c n))
                               (dlp)))))))
                 nu)
                (slp (fx+ i 1) (cdr ss)))))
        ;; Producer sends in batches of 32
        (let ((sbuf (make-vector 32 0)))
          (let plp ((base 0))
            (if (fx< base total)
                (let ((k (min 32 (fx- total base))))
                  (let fill ((j 0))
                    (if (fx< j k)
                        (begin
                          (vector-set! sbuf j (fx+ base j))
                          (fill (fx+ j 1)))))
                  (fiber-broadcast-send-batch! bc sbuf 0 k)
                  (plp (fx+ base k))))))
        (fiber-broadcast-close! bc)))
     ;; sum_{0..3999} i = 3999 * 4000 / 2 = 7998000
     (let chk ((i 0) (ss subs))
       (if (pair? ss)
           (begin
             (test-equal total (vector-ref counts i))
             (test-equal 7998000 (vector-ref sums i))
             (test-equal 0 (fiber-broadcast-lagged-count (car ss)))
             (chk (fx+ i 1) (cdr ss))))))

   ;; 8. Zero-spurious-wake watch updates (`fiber-watch-send-if-modified!` & `fiber-watch-send-replace!`)
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-send-if-modified! 'bad 1) #f)))
   (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-send-replace! 'bad 1) #f)))
   (let* ((w (make-fiber-watch '(a 1)))
          (rx (fiber-watch-subscribe w)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-send-if-modified! w 1 'not-proc) #f)))
     ;; Equal value -> returns #f, version unchanged, has-changed? stays #f, ZERO subscriber wakes!
     (test-equal #f (fiber-watch-send-if-modified! w '(a 1)))
     (test-equal 0 (fiber-watch-version w))
     (test-equal #f (fiber-watch-has-changed? rx))
     ;; Custom comparator returning #t suppresses update; returning #f publishes
     (test-equal #f (fiber-watch-send-if-modified! w '(a 999) (lambda (a b) (eq? (car a) (car b)))))
     (test-equal 0 (fiber-watch-version w))
     (test-equal #t (fiber-watch-send-if-modified! w '(b 2)))
     (test-equal 1 (fiber-watch-version w))
     (test-equal #t (fiber-watch-has-changed? rx))
     (test-equal '(b 2) (fiber-watch-borrow-and-update rx))
     ;; Custom comparator throwing exception cleanly unlocks mutex without poisoning watch!
     (test-equal 'cmp-boom
                 (with-exception-catcher
                  (lambda (e) e)
                  (lambda ()
                    (fiber-watch-send-if-modified! w '(c 3) (lambda (a b) (raise 'cmp-boom))))))
     (test-equal 1 (fiber-watch-version w))
     ;; Verify parked subscriber is NOT woken on unchanged send-if-modified!, and wakes on real change
     (let ((woke-val 'unset)
           (ready (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (fiber-watch-changed! rx 2.0)
             (set! woke-val (fiber-watch-borrow rx)))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (test-equal #f (fiber-watch-send-if-modified! w '(b 2)))
          (test-equal #f (fiber-watch-send-if-modified! w '(b 2)))
          (test-equal 1 (fiber-watch-version w))
          (test-equal #t (fiber-watch-send-if-modified! w '(c 3)))))
       (test-equal '(c 3) woke-val))
     ;; `fiber-watch-send-replace!` returns exact previous value (including #f) and bumps version
     (test-equal '(c 3) (fiber-watch-send-replace! w #f))
     (test-equal #f (fiber-watch-ref w))
     (test-equal #f (fiber-watch-send-replace! w 'final))
     (test-equal 'final (fiber-watch-ref w))
     (test-equal 4 (fiber-watch-version w))
     ;; Closed watch raises on both send-if-modified! and send-replace!
     (fiber-watch-close! w)
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-send-if-modified! w 'final) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-watch-send-replace! w 'x) #f))))))

;;;============================================================================

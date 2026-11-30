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
     (test-equal #f (fiber-cancel-token-cancelled? parent)))))

;;;============================================================================

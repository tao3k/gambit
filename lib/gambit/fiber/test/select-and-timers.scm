;;;============================================================================

;;; File: "select-and-timers.scm"

;;; (gambit fiber) — Multi-Channel Select, Timers & Broadcast Cancel Tests

;;;============================================================================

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

;; Non-accumulating periodic fiber-ticker: validation, monotonic ticks,
;; cap=1 non-accumulating backpressure, immediate stop wakeup (< 0.5s on 10s
;; interval), idempotent double-stop, and fiber-select composition.
(test-assert (not (fiber-ticker? 123)))
(test-error (fiber-ticker-channel 123))
(test-error (fiber-ticker-stop! 123))
(test-error (make-fiber-ticker 0))
(test-error (make-fiber-ticker -0.1))
(test-error (make-fiber-ticker 'bad))
(test-error (make-fiber-ticker 0.05)) ;; outside run-fibers

(run-fibers
 (lambda ()
   ;; 3 monotonic ticks + clean stop -> #!eof
   (let* ((tk (make-fiber-ticker 0.005))
          (ch (fiber-ticker-channel tk)))
     (test-assert (fiber-ticker? tk))
     (test-assert (fiber-channel-spsc? ch))
     (let* ((t1 (fiber-recv! ch))
            (t2 (fiber-recv! ch))
            (t3 (fiber-recv! ch)))
       (test-assert (and (fixnum? t1) (fx>= t1 1)))
       (test-assert (fx> t2 t1))
       (test-assert (fx> t3 t2)))
     (fiber-ticker-stop! tk)
     (fiber-ticker-stop! tk) ;; idempotent
     ;; Drain any single buffered tick then observe #!eof
     (let drain ()
       (if (not (eof-object? (fiber-recv! ch)))
           (drain)))
     (test-assert (fiber-channel-closed? ch)))

   ;; Non-accumulating cap=1 backpressure: sleeping 5x interval leaves <= 1 queued tick
   (let* ((tk (make-fiber-ticker 0.004))
          (ch (fiber-ticker-channel tk)))
     (fiber-sleep! 0.025)
     (fiber-ticker-stop! tk)
     (let ((first (fiber-try-recv! ch 'empty))
           (second (fiber-try-recv! ch 'empty)))
       (test-assert (or (fixnum? first) (eof-object? first)))
       (test-assert (eof-object? second))))

   ;; Immediate stop wakeup on a 10.0s interval completes well under 0.5s
   (let* ((t0 (real-time))
          (tk (make-fiber-ticker 10.0))
          (ch (fiber-ticker-channel tk)))
     (fiber-sleep! 0.005)
     (fiber-ticker-stop! tk)
     (test-assert (eof-object? (fiber-recv! ch)))
     (test-assert (< (- (real-time) t0) 0.5)))

   ;; Zero-allocation inline fiber-select fast-poll tests:
   ;; 1. Fair carrier-local rotation across 4 ready channels inside fiber-select macro
   (let ((c0 (make-fiber-channel 4))
         (c1 (make-fiber-channel 4))
         (c2 (make-fiber-channel 4))
         (c3 (make-fiber-channel 4))
         (hits (make-vector 4 0)))
     (fiber-try-send! c0 0)
     (fiber-try-send! c1 1)
     (fiber-try-send! c2 2)
     (fiber-try-send! c3 3)
     (let lp ((k 0))
       (if (fx< k 160)
           (let ((idx (fiber-select
                        (recv: c0 (v) (fiber-try-send! c0 v) 0)
                        (recv: c1 (v) (fiber-try-send! c1 v) 1)
                        (recv: c2 (v) (fiber-try-send! c2 v) 2)
                        (recv: c3 (v) (fiber-try-send! c3 v) 3))))
             (vector-set! hits idx (fx+ (vector-ref hits idx) 1))
             (lp (fx+ k 1)))))
     (test-equal 40 (vector-ref hits 0))
     (test-equal 40 (vector-ref hits 1))
     (test-equal 40 (vector-ref hits 2))
     (test-equal 40 (vector-ref hits 3)))

   ;; 2. Exact once-only evaluation of channel/value expressions + default-only + timeout validation
   (let ((evals 0)
         (c0 (make-fiber-channel 1))
         (c1 (make-fiber-channel 1)))
     (fiber-try-send! c1 'ok)
     (test-equal 'only-def (fiber-select (default: 'only-def)))
     (test-equal 'ok
       (fiber-select
         (recv: (begin (set! evals (fx+ evals 1)) c0) (v) v)
         (recv: (begin (set! evals (fx+ evals 1)) c1) (v) v)
         (timeout: 0 'to)))
     (test-equal 2 evals)
     (test-equal 'to
       (fiber-select
         (recv: c0 (v) v)
         (recv: c1 (v) v)
         (timeout: 0 'to)))
     ;; Negative timeout still raises even if a channel is ready
     (fiber-try-send! c0 'ready)
     (test-equal #t
       (with-exception-catcher (lambda (e) #t)
         (lambda ()
           (fiber-select
             (recv: c0 (v) v)
             (timeout: -0.1 'bad))
           #f)))
     (test-equal 'ready (fiber-try-recv! c0 #f)))

   ;; 3. Native fiber-unbounded-channel recv: integration in fiber-select & fiber-select-ops
   (let ((uch (make-fiber-unbounded-channel))
         (bch (make-fiber-channel 2)))
     ;; Fast-path #f payload, timeout on empty, and mixed bounded + unbounded select
     (test-equal 'to
       (fiber-select
         (recv: uch (v) v)
         (recv: bch (v) v)
         (timeout: 0.004 'to)))
     (fiber-unbounded-send! uch #f)
     (test-equal #f
       (fiber-select
         (recv: uch (v) v)
         (recv: bch (v) v)
         (default: 'miss)))
     ;; Blocking select woken by send! on unbounded channel
     (let ((got 'unset)
           (ready (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (set! got
                   (fiber-select
                     (recv: bch (v) (cons 'b v))
                     (recv: uch (v) (cons 'u v))
                     (timeout: 2.0 'to))))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (fiber-unbounded-send! uch 777)))
       (test-equal '(u . 777) got))
     ;; Multi-producer (send! + send-batch!) -> fiber-select consumer SMP stress + close EOF
     (let ((uch2 (make-fiber-unbounded-channel))
           (bch2 (make-fiber-channel 4))
           (sum 0)
           (cnt 0)
           (saw-eof #f))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (let ((sbuf (make-vector 20 0)))
               (let lp ((i 0))
                 (if (fx< i 20)
                     (begin (vector-set! sbuf i i) (lp (fx+ i 1)))))
               (fiber-unbounded-send-batch! uch2 sbuf)
               (let slp ((i 20))
                 (if (fx< i 100)
                     (begin
                       (fiber-unbounded-send! uch2 i)
                       (if (fx= (fxand i 7) 0) (fiber-yield))
                       (slp (fx+ i 1)))))
               (fiber-unbounded-close! uch2)))
           nu)
          (fiber-spawn
           (lambda ()
             (let lp ()
               (let ((v (fiber-select
                          (recv: bch2 (x) x)
                          (recv: uch2 (x) x))))
                 (if (eof-object? v)
                     (set! saw-eof #t)
                     (begin
                       (set! sum (fx+ sum v))
                       (set! cnt (fx+ cnt 1))
                       (lp))))))
           nu)))
       (test-equal 100 cnt)
       (test-equal 4950 sum)
       (test-equal #t saw-eof)))

   ;; 4. Cancel-safe 9-state fiber-oneshot recv: integration in fiber-select & fiber-select-ops
   (let ((os1 (make-fiber-oneshot))
         (bch (make-fiber-channel 2)))
     ;; Fast-path #f payload on already-sent oneshot
     (fiber-oneshot-send! os1 #f)
     (test-equal #f
       (fiber-select
         (recv: bch (v) v)
         (recv: os1 (v) v)
         (default: 'miss)))
     ;; Blocking select woken by fiber-oneshot-send!
     (let ((os2 (make-fiber-oneshot))
           (got 'unset)
           (ready (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (set! got
                   (fiber-select
                     (recv: bch (v) (cons 'b v))
                     (recv: os2 (v) (cons 'o v))
                     (timeout: 2.0 'to))))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (fiber-oneshot-send! os2 909)))
       (test-equal '(o . 909) got))
     ;; Blocking select woken by fiber-oneshot-close! (#!eof)
     (let ((os3 (make-fiber-oneshot))
           (got 'unset)
           (ready (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (set! got
                   (fiber-select
                     (recv: os3 (v) v)
                     (timeout: 2.0 'to))))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (fiber-oneshot-close! os3)))
       (test-equal #!eof got))
     ;; Cancel-safety & rollback 9 -> 0: timeout wins select -> oneshot remains reusable!
     (let ((os4 (make-fiber-oneshot)))
       (test-equal 'to
         (fiber-select
           (recv: os4 (v) v)
           (recv: bch (v) v)
           (timeout: 0.005 'to)))
       (test-equal #t (fiber-oneshot-send! os4 'reused-ok))
       (test-equal 'reused-ok (fiber-oneshot-recv! os4)))
     ;; Multi-arm select with full send: + live recv: (closing send-ch does not spin-abort!)
     (let ((full-ch (make-fiber-channel 1))
           (live-ch (make-fiber-channel 1))
           (got 'unset)
           (ready (make-fiber-oneshot)))
       (fiber-send! full-ch 'occupy)
       (with-nursery
        (lambda (nu)
          (fiber-spawn
           (lambda ()
             (fiber-oneshot-send! ready #t)
             (set! got
                   (fiber-select
                     (send: full-ch 1 () 'sent-ok)
                     (recv: live-ch (v) v)
                     (timeout: 2.0 'to))))
           nu)
          (fiber-oneshot-recv! ready)
          (fiber-yield)
          (fiber-send! live-ch 'live-ok)))
       (test-equal 'live-ok got))
     ;; 60-round SMP cancel-safety race: send! racing select+timeout never drops payload!
     (let ((ok 0))
       (let rlp ((r 0))
         (if (fx< r 60)
             (let ((os (make-fiber-oneshot))
                   (res 'unset))
               (with-nursery
                (lambda (nu)
                  (fiber-spawn
                   (lambda ()
                     (set! res
                           (fiber-select
                             (recv: os (v) v)
                             (timeout: 0.0004 'to))))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand r 1) 0) (fiber-yield))
                     (fiber-oneshot-send! os r))
                   nu)))
               ;; Either select delivered r, or timeout won and r is STILL intact in os!
               (if (or (equal? res r)
                       (and (eq? res 'to) (equal? (fiber-oneshot-recv! os) r)))
                   (set! ok (fx+ ok 1)))
               (rlp (fx+ r 1)))))
       (test-equal 60 ok))

     ;; 15. Native `fiber-watch-receiver`, `fiber-broadcast-receiver`, and zero-channel
     ;;     `fiber-cancel-token` in `fiber-select` / `fiber-select-ops`
     ;; (a) fiber-watch-receiver: fast poll (#f payload), park+wake (send! & modify!),
     ;;     multi-subscriber broadcast, close with unseen update -> #!eof, cancel-safety
     (let* ((w (make-fiber-watch 'init))
            (rx1 (fiber-watch-subscribe w))
            (rx2 (fiber-watch-subscribe w))
            (other (make-fiber-channel 1)))
       (test-equal 'def
         (fiber-select
           (recv: rx1 (v) v)
           (default: 'def)))
       ;; Fast-path #f payload + borrow refresh
       (fiber-watch-send! w #f)
       (test-equal #f
         (fiber-select
           (recv: rx1 (v) v)
           (default: 'missed)))
       (test-equal #f (fiber-watch-borrow rx1))
       ;; Cancel-safety: other arm wins while rx2 has unseen update -> rx2 untouched!
       (fiber-send! other 'other-val)
       (let ((won-other? #f))
         (let lp ((k 0))
           (if (and (not won-other?) (fx< k 10))
               (let ((r (fiber-select
                          (recv: other (v) (cons 'other v))
                          (default: 'none))))
                 (if (and (pair? r) (eq? (car r) 'other))
                     (set! won-other? #t)
                     (lp (fx+ k 1))))))
         (test-equal #t won-other?))
       (test-equal #t (fiber-watch-has-changed? rx2))
       (test-equal #f
         (fiber-select
           (recv: rx2 (v) v)
           (default: 'missed)))
       ;; Parked multi-subscriber wake via fiber-watch-modify!
       (let ((woken (make-atomic-fxbox 0))
             (ready (make-atomic-fxbox 0)))
         (with-nursery
          (lambda (nu)
            (for-each
             (lambda (rx)
               (fiber-spawn
                (lambda ()
                  (atomic-fxbox+/fetch! ready 1)
                  (let ((v (fiber-select
                             (recv: rx (x) x)
                             (timeout: 2.0 'to))))
                    (if (equal? v 'modified-val)
                        (atomic-fxbox+/fetch! woken 1))))
                nu))
             (list rx1 rx2))
            (let spin ()
              (if (fx< (atomic-fxbox-ref ready) 2)
                  (begin (fiber-yield) (spin))))
            (fiber-yield)
            (fiber-watch-modify! w (lambda (_) 'modified-val))))
         (test-equal 2 (atomic-fxbox-ref woken)))
       ;; Unseen update before close delivers update first, then #!eof
       (fiber-watch-send! w 'final-val)
       (fiber-watch-close! w)
       (test-equal 'final-val
         (fiber-select
           (recv: rx1 (v) v)
           (default: 'missed)))
       (test-equal #!eof
         (fiber-select
           (recv: rx1 (v) v)
           (default: 'missed))))

     ;; (b) fiber-broadcast-receiver: fast poll (#f payload), lag clamping,
     ;;     parked multi-subscriber wake, close -> #!eof, cancel-safety
     (let* ((bc (make-fiber-broadcast 2))
            (s1 (fiber-broadcast-subscribe bc))
            (s2 (fiber-broadcast-subscribe bc)))
       (test-equal 'def
         (fiber-select
           (recv: s1 (v) v)
           (default: 'def)))
       (fiber-broadcast-send! bc #f)
       (test-equal #f
         (fiber-select
           (recv: s1 (v) v)
           (default: 'missed)))
       ;; Overflow s2 (cap=2, send 4 more -> total 5; s2 next=0 -> oldest=3 -> lag=3)
       (fiber-broadcast-send! bc 'm1)
       (fiber-broadcast-send! bc 'm2)
       (fiber-broadcast-send! bc 'm3)
       (fiber-broadcast-send! bc 'm4)
       (test-equal 'm3
         (fiber-select
           (recv: s2 (v) v)
           (default: 'missed)))
       (test-equal 3 (fiber-broadcast-lagged-count s2))
       (test-equal 'm4
         (fiber-select
           (recv: s2 (v) v)
           (default: 'missed)))
       ;; Catch up s1 then park both s1 and s2 in fiber-select, wake via send!, then close -> #!eof
       (fiber-broadcast-try-recv! s1)
       (fiber-broadcast-try-recv! s1)
       (let ((woken (make-atomic-fxbox 0))
             (ready (make-atomic-fxbox 0)))
         (with-nursery
          (lambda (nu)
            (for-each
             (lambda (sub)
               (fiber-spawn
                (lambda ()
                  (atomic-fxbox+/fetch! ready 1)
                  (let ((v (fiber-select
                             (recv: sub (x) x)
                             (timeout: 2.0 'to))))
                    (if (equal? v 'live-bc)
                        (atomic-fxbox+/fetch! woken 1))))
                nu))
             (list s1 s2))
            (let spin ()
              (if (fx< (atomic-fxbox-ref ready) 2)
                  (begin (fiber-yield) (spin))))
            (fiber-yield)
            (fiber-broadcast-send! bc 'live-bc)))
         (test-equal 2 (atomic-fxbox-ref woken)))
       (let ((eof-got 'unset)
             (ready (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! ready #t)
               (set! eof-got
                     (fiber-select
                       (recv: s1 (v) v)
                       (timeout: 2.0 'to))))
             nu)
            (fiber-oneshot-recv! ready)
            (fiber-yield)
            (fiber-broadcast-close! bc)))
         (test-equal #!eof eof-got)))

     ;; (c) Zero-channel hierarchical fiber-cancel-token in fiber-select &
     ;;     combined 6-endpoint server loop + with-fiber-cancel-timeout
     (let* ((parent (make-fiber-cancel-token))
            (child (fiber-cancel-token-child parent))
            (idle-bch (make-fiber-channel 1))
            (idle-uch (make-fiber-unbounded-channel))
            (idle-os (make-fiber-oneshot))
            (idle-w (make-fiber-watch 0))
            (idle-wrx (fiber-watch-subscribe idle-w))
            (idle-bc (make-fiber-broadcast 2))
            (idle-bcrx (fiber-broadcast-subscribe idle-bc)))
       ;; Uncancelled token misses default
       (test-equal 'def
         (fiber-select
           (recv: child (v) v)
           (default: 'def)))
       ;; 6-endpoint unified fiber-select woken by parent -> child cancel cascade
       (let ((got 'unset)
             (ready (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! ready #t)
               (set! got
                     (fiber-select
                       (recv: idle-bch (v) (cons 'bch v))
                       (recv: idle-uch (v) (cons 'uch v))
                       (recv: idle-os (v) (cons 'os v))
                       (recv: idle-wrx (v) (cons 'watch v))
                       (recv: idle-bcrx (v) (cons 'bc v))
                       (recv: child (v) (cons 'cancel v))
                       (timeout: 2.0 'to))))
             nu)
            (fiber-oneshot-recv! ready)
            (fiber-yield)
            (fiber-cancel-token-cancel! parent)))
         (test-equal '(cancel . #t) got))
       ;; Already-cancelled token hits fast poll immediately
       (test-equal #t
         (fiber-select
           (recv: child (v) v)
           (default: 'missed)))
       ;; Composes directly with with-fiber-cancel-timeout (zero channel allocation!)
       (test-equal 'scoped-cancel
         (with-fiber-cancel-timeout
          0.01
          (lambda (tok)
            (fiber-select
              (recv: idle-bch (v) v)
              (recv: tok (_) 'scoped-cancel)
              (timeout: 2.0 'to)))))
       ;; Procedural fiber-select-ops across watch + broadcast + cancel-token
       (let ((w3 (make-fiber-watch 1))
             (bc3 (make-fiber-broadcast 2))
             (t3 (make-fiber-cancel-token)))
         (let ((wr3 (fiber-watch-subscribe w3))
               (br3 (fiber-broadcast-subscribe bc3)))
           (fiber-cancel-token-cancel! t3)
           (call-with-values
            (lambda ()
              (fiber-select-ops (list (cons 'recv wr3)
                                      (cons 'recv br3)
                                      (cons 'recv t3))))
            (lambda (idx val)
              (test-equal 2 idx)
              (test-equal #t val))))))

     ;; (d) 40-round SMP Dekker race across watch + broadcast + cancel-token + timeout
     (let ((ok 0))
       (let rlp ((r 0))
         (if (fx< r 40)
             (let* ((w (make-fiber-watch 0))
                    (wrx (fiber-watch-subscribe w))
                    (bc (make-fiber-broadcast 2))
                    (bcrx (fiber-broadcast-subscribe bc))
                    (tok (make-fiber-cancel-token))
                    (mode (fxremainder r 3))
                    (res 'unset))
               (with-nursery
                (lambda (nu)
                  (fiber-spawn
                   (lambda ()
                     (set! res
                           (fiber-select
                             (recv: wrx (v) (cons 'w v))
                             (recv: bcrx (v) (cons 'b v))
                             (recv: tok (v) (cons 't v))
                             (timeout: 2.0 'to))))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand r 1) 0) (fiber-yield))
                     (cond
                       ((fx= mode 0) (fiber-watch-send! w r))
                       ((fx= mode 1) (fiber-broadcast-send! bc r))
                       (else (fiber-cancel-token-cancel! tok))))
                   nu)))
               (if (cond
                     ((fx= mode 0) (equal? res (cons 'w r)))
                     ((fx= mode 1) (equal? res (cons 'b r)))
                     (else (equal? res '(t . #t))))
                   (set! ok (fx+ ok 1)))
               (rlp (fx+ r 1)))))
       (test-equal 40 ok))

     ;; 16. Zero-channel native `fiber-task`, `fiber-promise`, `fiber-latch`, and
     ;;     `fiber-join-set` in `fiber-select` / `fiber-select-ops` (10/10 endpoints!)
     ;; (a) fiber-task: fast-poll (#f payload), parked OK wake, parked ERR propagation, cancel-safety
     (let ((g1 (make-fiber-oneshot))
           (g2 (make-fiber-oneshot))
           (idle (make-fiber-channel 1)))
       (with-nursery
        (lambda (nu)
          (let ((t-ok (fiber-async (lambda () (fiber-oneshot-recv! g1) #f) nu))
                (t-err (fiber-async (lambda () (fiber-oneshot-recv! g2) (raise 'task-sel-err)))))
            (test-equal 'def
              (fiber-select
                (recv: t-ok (v) v)
                (default: 'def)))
            ;; Parked select woken by task completion (#f payload)
            (let ((got 'unset)
                  (ready (make-fiber-oneshot)))
              (with-nursery
               (lambda (nu2)
                 (fiber-spawn
                  (lambda ()
                    (fiber-oneshot-send! ready #t)
                    (set! got
                          (fiber-select
                            (recv: idle (v) v)
                            (recv: t-ok (v) v)
                            (timeout: 2.0 'to))))
                  nu2)
                 (fiber-oneshot-recv! ready)
                 (fiber-yield)
                 (fiber-oneshot-send! g1 #t)))
              (test-equal #f got))
            ;; Parked select re-raises exception when task fails
            (let ((caught 'unset)
                  (ready (make-fiber-oneshot)))
              (with-nursery
               (lambda (nu2)
                 (fiber-spawn
                  (lambda ()
                    (fiber-oneshot-send! ready #t)
                    (set! caught
                          (with-exception-catcher
                           (lambda (e) e)
                           (lambda ()
                             (fiber-select
                               (recv: idle (v) v)
                               (recv: t-err (v) v)
                               (timeout: 2.0 'to))))))
                  nu2)
                 (fiber-oneshot-recv! ready)
                 (fiber-yield)
                 (fiber-oneshot-send! g2 #t)))
              (test-equal 'task-sel-err caught))))))

     ;; (b) fiber-promise: multi-waiter parked wake (#f payload) & fail! propagation
     (let ((p1 (make-fiber-promise))
           (p2 (make-fiber-promise))
           (idle (make-fiber-channel 1))
           (woken (make-atomic-fxbox 0))
           (ready (make-atomic-fxbox 0)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 3)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (atomic-fxbox+/fetch! ready 1)
                     (let ((v (fiber-select
                                (recv: idle (x) x)
                                (recv: p1 (x) x)
                                (timeout: 2.0 'to))))
                       (if (eq? v #f)
                           (atomic-fxbox+/fetch! woken 1))))
                   nu)
                  (lp (fx+ i 1)))))
          (let spin ()
            (if (fx< (atomic-fxbox-ref ready) 3)
                (begin (fiber-yield) (spin))))
          (fiber-yield)
          (fiber-promise-deliver! p1 #f)))
       (test-equal 3 (atomic-fxbox-ref woken))
       (fiber-promise-fail! p2 'prom-sel-err)
       (test-equal 'prom-sel-err
         (with-exception-catcher
          (lambda (e) e)
          (lambda ()
            (fiber-select
              (recv: p2 (v) v)
              (default: 'missed))))))

     ;; (c) fiber-latch: zero-channel countdown 2->1 (stays parked) -> 1->0 (broadcast wakes!)
     (let ((lt (make-fiber-latch 2))
           (idle (make-fiber-channel 1))
           (woken (make-atomic-fxbox 0))
           (ready (make-atomic-fxbox 0)))
       (test-equal 'def
         (fiber-select
           (recv: lt (v) v)
           (default: 'def)))
       (with-nursery
        (lambda (nu)
          (let lp ((i 0))
            (if (fx< i 3)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (atomic-fxbox+/fetch! ready 1)
                     (if (eq? (fiber-select
                                (recv: idle (x) x)
                                (recv: lt (x) x)
                                (timeout: 2.0 'to))
                              #t)
                         (atomic-fxbox+/fetch! woken 1)))
                   nu)
                  (lp (fx+ i 1)))))
          (let spin ()
            (if (fx< (atomic-fxbox-ref ready) 3)
                (begin (fiber-yield) (spin))))
          (fiber-yield)
          (fiber-latch-count-down! lt 1)
          (fiber-yield)
          (test-equal 0 (atomic-fxbox-ref woken))
          (fiber-latch-count-down! lt 1)))
       (test-equal 3 (atomic-fxbox-ref woken))
       (test-equal #t
         (fiber-select
           (recv: lt (v) v)
           (default: 'missed))))

     ;; (d) fiber-join-set: empty -> #!eof, streaming 5 tasks (including #f & error),
     ;;     cancel-safety, and 10-endpoint unified fiber-select
     (let ((js (make-fiber-join-set))
           (idle (make-fiber-channel 1)))
       (test-equal #!eof
         (fiber-select
           (recv: js (v) v)
           (default: 'missed)))
       (let ((g (make-fiber-latch 1)))
         (fiber-join-set-spawn! js (lambda () (fiber-latch-wait! g) 10))
         (fiber-join-set-spawn! js (lambda () (fiber-latch-wait! g) 20))
         (fiber-join-set-spawn! js (lambda () (fiber-latch-wait! g) #f))
         (fiber-join-set-spawn! js (lambda () (fiber-latch-wait! g) (raise 'js-sel-err)))
         (test-equal 'def
           (fiber-select
             (recv: js (v) v)
             (default: 'def)))
         (fiber-latch-count-down! g 1)
         (let ((sum 0) (f-cnt 0) (err-cnt 0))
           (let drain ()
             (let ((r (with-exception-catcher
                       (lambda (e) (cons 'caught e))
                       (lambda ()
                         (fiber-select
                           (recv: idle (v) v)
                           (recv: js (v) v)
                           (timeout: 2.0 'to))))))
               (cond
                 ((eof-object? r) #!void)
                 ((eq? r #f) (set! f-cnt (fx+ f-cnt 1)) (drain))
                 ((and (pair? r) (eq? (car r) 'caught) (eq? (cdr r) 'js-sel-err))
                  (set! err-cnt (fx+ err-cnt 1)) (drain))
                 ((fixnum? r) (set! sum (fx+ sum r)) (drain))
                 (else (test-equal 'unexpected r)))))
           (test-equal 30 sum)
           (test-equal 1 f-cnt)
           (test-equal 1 err-cnt))))

     ;; (e) All 10 selectable endpoints in ONE unified fiber-select + 40-round SMP race
     (let* ((e1 (make-fiber-channel 1))
            (e2 (make-fiber-unbounded-channel))
            (e3 (make-fiber-oneshot))
            (e4w (make-fiber-watch 0))
            (e4 (fiber-watch-subscribe e4w))
            (e5b (make-fiber-broadcast 2))
            (e5 (fiber-broadcast-subscribe e5b))
            (e6 (make-fiber-cancel-token))
            (e7g (make-fiber-oneshot))
            (e8 (make-fiber-promise))
            (e9 (make-fiber-latch 1))
            (e10 (make-fiber-join-set))
            (e10g (make-fiber-oneshot)))
       (with-nursery
        (lambda (nu)
          (let ((e7 (fiber-async (lambda () (fiber-oneshot-recv! e7g) 't7) nu)))
            (fiber-join-set-spawn! e10 (lambda () (fiber-oneshot-recv! e10g) 'js10))
            (let ((got 'unset)
                  (ready (make-fiber-oneshot)))
              (with-nursery
               (lambda (nu2)
                 (fiber-spawn
                  (lambda ()
                    (fiber-oneshot-send! ready #t)
                    (set! got
                          (fiber-select
                            (recv: e1 (v) (cons 1 v))
                            (recv: e2 (v) (cons 2 v))
                            (recv: e3 (v) (cons 3 v))
                            (recv: e4 (v) (cons 4 v))
                            (recv: e5 (v) (cons 5 v))
                            (recv: e6 (v) (cons 6 v))
                            (recv: e7 (v) (cons 7 v))
                            (recv: e8 (v) (cons 8 v))
                            (recv: e9 (v) (cons 9 v))
                            (recv: e10 (v) (cons 10 v))
                            (timeout: 2.0 'to))))
                  nu2)
                 (fiber-oneshot-recv! ready)
                 (fiber-yield)
                 (fiber-promise-deliver! e8 'p8-won)))
              (test-equal '(8 . p8-won) got))
            ;; Release e7 and e10 cleanly
            (fiber-oneshot-send! e7g #t)
            (fiber-oneshot-send! e10g #t)
            (test-equal 'js10 (fiber-join-set-join-next! e10))))))

     ;; 40-round SMP Dekker race across promise, latch, and join-set
     (let ((ok 0))
       (let rlp ((r 0))
         (if (fx< r 40)
             (let ((p (make-fiber-promise))
                   (lt (make-fiber-latch 1))
                   (js (make-fiber-join-set))
                   (js-g (make-fiber-oneshot))
                   (mode (fxremainder r 3))
                   (res 'unset))
               (fiber-join-set-spawn! js (lambda () (fiber-oneshot-recv! js-g) r))
               (with-nursery
                (lambda (nu)
                  (fiber-spawn
                   (lambda ()
                     (set! res
                           (fiber-select
                             (recv: p (v) (cons 'p v))
                             (recv: lt (v) (cons 'l v))
                             (recv: js (v) (cons 'j v))
                             (timeout: 2.0 'to))))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand r 1) 0) (fiber-yield))
                     (cond
                       ((fx= mode 0) (fiber-promise-deliver! p r))
                       ((fx= mode 1) (fiber-latch-count-down! lt 1))
                       (else (fiber-oneshot-send! js-g #t))))
                   nu)))
               (if (not (fx= mode 2))
                   (begin
                     (fiber-oneshot-send! js-g #t)
                     (fiber-join-set-join-next! js)))
               (if (cond
                     ((fx= mode 0) (equal? res (cons 'p r)))
                     ((fx= mode 1) (equal? res '(l . #t)))
                     (else (equal? res (cons 'j r))))
                   (set! ok (fx+ ok 1)))
               (rlp (fx+ r 1)))))
       (test-equal 40 ok))

     ;; 17. Direct `fiber-ticker-tick!`, `fiber-ticker-stopped?`, `with-fiber-ticker`,
     ;;     and native `fiber-ticker` in `fiber-select` / `fiber-select-ops` (11/11 endpoints!)
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-ticker-stopped? 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-ticker-tick! 'bad) #f)))
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (with-fiber-ticker 0.01 'not-proc) #f)))
     (let ((escaped-tk #f))
       (test-equal 'ticks-ok
         (with-fiber-ticker
          0.005
          (lambda (tk)
            (set! escaped-tk tk)
            (test-equal #f (fiber-ticker-stopped? tk))
            (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-ticker-tick! tk -1) #f)))
            ;; Direct timed tick & untimed tick
            (let* ((t1 (fiber-ticker-tick! tk 1.0 'to))
                   (idle (make-fiber-channel 1))
                   ;; Native fiber-ticker directly inside fiber-select!
                   (t2 (fiber-select
                         (recv: idle (v) v)
                         (recv: tk (n) n)
                         (timeout: 1.0 'to))))
              (test-assert (and (fixnum? t1) (fx>= t1 1)))
              (test-assert (and (fixnum? t2) (fx> t2 t1)))
              ;; Procedural fiber-select-ops with fiber-ticker
              (call-with-values
               (lambda ()
                 (fiber-select-ops (list (cons 'recv idle) (cons 'recv tk)) #f 1.0))
               (lambda (idx val)
                 (test-equal 1 idx)
                 (test-assert (and (fixnum? val) (fx> val t2)))))
              'ticks-ok))))
       ;; Lexical exit automatically stopped ticker & closed tick channel -> #!eof
       (test-equal #t (fiber-ticker-stopped? escaped-tk))
       (let drain ((k 0))
         (let ((v (fiber-ticker-tick! escaped-tk 0.1 'to)))
           (if (and (not (eof-object? v)) (fx< k 3))
               (drain (fx+ k 1))
               (test-equal #!eof v)))))
     ;; Exception inside with-fiber-ticker still stops ticker cleanly
     (let ((err-tk #f))
       (test-equal 'tk-boom
         (with-exception-catcher
          (lambda (e) e)
          (lambda ()
            (with-fiber-ticker
             0.01
             (lambda (tk)
               (set! err-tk tk)
               (raise 'tk-boom))))))
       (test-equal #t (fiber-ticker-stopped? err-tk)))

     ;; 18. Wait-free `fiber-notify-try-wait!` & Cancel-Safe Native `fiber-notify` in
     ;;     `fiber-select` / `fiber-select-ops` (Complete 12/12 Unified Endpoints!)
     (test-equal #t (with-exception-catcher (lambda (e) #t) (lambda () (fiber-notify-try-wait! 'bad) #f)))
     (let ((n (make-fiber-notify))
           (idle (make-fiber-channel 1)))
       ;; Wait-free try-wait! consumes stored permit cleanly
       (test-equal #f (fiber-notify-try-wait! n))
       (fiber-notify-one! n)
       (test-equal #t (fiber-notify-try-wait! n))
       (test-equal #f (fiber-notify-try-wait! n))
       ;; Fast-poll select hit on pre-notified fiber-notify
       (fiber-notify-one! n)
       (test-equal 'notified-fast
                   (fiber-select
                     (recv: idle (v) v)
                     (recv: n (ok) (if ok 'notified-fast 'bad))
                     (default: 'miss)))
       (test-equal #f (fiber-notify-try-wait! n))
       ;; Parked select woken by concurrent fiber-notify-one!
       (let ((got 'unset)
             (ready (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! ready #t)
               (set! got
                     (fiber-select
                       (recv: idle (v) v)
                       (recv: n (ok) (list 'woken ok))
                       (timeout: 2.0 'to))))
             nu)
            (fiber-oneshot-recv! ready)
            (fiber-yield)
            (fiber-notify-one! n)))
         (test-equal '(woken #t) got)
         (test-equal #f (fiber-notify-try-wait! n)))
       ;; Procedural fiber-select-ops with fiber-notify
       (fiber-notify-one! n)
       (call-with-values
        (lambda ()
          (fiber-select-ops (list (cons 'recv idle) (cons 'recv n)) #f 1.0))
        (lambda (idx val)
          (test-equal 1 idx)
          (test-equal #t val)))
       ;; Cancel-safety: when another arm wins, a concurrent permit on `n` is NEVER lost!
       (let ((ch (make-fiber-channel 1)))
         (fiber-send! ch 'ch-wins)
         (fiber-notify-one! n)
         (let ((win (fiber-select
                      (recv: ch (v) (cons 'ch v))
                      (recv: n (ok) (cons 'n ok)))))
           (cond
             ((eq? (car win) 'ch)
              (test-equal 'ch-wins (cdr win))
              ;; Permit on n MUST still be preserved!
              (test-equal #t (fiber-notify-try-wait! n)))
             (else
              (test-equal #t (cdr win))
              (test-equal 'ch-wins (fiber-try-recv! ch 'missing)))))))

     ;; 40-round tight SMP race: fiber-select across fiber-notify + channel
     (let ((ns-ok 0))
       (let rlp ((r 0))
         (if (fx< r 40)
             (let ((n (make-fiber-notify))
                   (ch (make-fiber-channel 1))
                   (res 'unset))
               (with-nursery
                (lambda (nu)
                  (fiber-spawn
                   (lambda ()
                     (set! res
                           (fiber-select
                             (recv: ch (v) (cons 'ch v))
                             (recv: n (ok) (cons 'n ok))
                             (timeout: 2.0 'to))))
                   nu)
                  (fiber-spawn
                   (lambda ()
                     (if (fx= (fxand r 1) 0)
                         (fiber-notify-one! n)
                         (fiber-send! ch r)))
                   nu)))
               (if (if (fx= (fxand r 1) 0)
                       (equal? res '(n . #t))
                       (equal? res (cons 'ch r)))
                   (set! ns-ok (fx+ ns-ok 1)))
               (rlp (fx+ r 1)))))
       (test-equal 40 ns-ok))

     ;; Complete 12/12 Unified Selectable Endpoints in one fiber-select!
     (with-fiber-ticker
      10.0
      (lambda (tk)
        (let* ((ch (make-fiber-channel 1))
               (uch (make-fiber-unbounded-channel))
               (os (make-fiber-oneshot))
               (w (make-fiber-watch 0))
               (wrx (fiber-watch-subscribe w))
               (bc (make-fiber-broadcast 2))
               (brx (fiber-broadcast-subscribe bc))
               (ct (make-fiber-cancel-token))
               (tg (make-fiber-oneshot))
               (tsk (fiber-async (lambda () (fiber-oneshot-recv! tg) 't)))
               (pr (make-fiber-promise))
               (lt (make-fiber-latch 1))
               (js (make-fiber-join-set))
               (jsg (make-fiber-oneshot))
               (nt (make-fiber-notify)))
          (fiber-join-set-spawn! js (lambda () (fiber-oneshot-recv! jsg) 'j))
          (let ((res 'unset))
            (with-nursery
             (lambda (nu)
               (fiber-spawn
                (lambda ()
                  (set! res
                        (fiber-select
                          (recv: ch (v) (cons 'ch v))
                          (recv: uch (v) (cons 'uch v))
                          (recv: os (v) (cons 'os v))
                          (recv: wrx (v) (cons 'w v))
                          (recv: brx (v) (cons 'bc v))
                          (recv: ct (v) (cons 'ct v))
                          (recv: tsk (v) (cons 'tsk v))
                          (recv: pr (v) (cons 'pr v))
                          (recv: lt (v) (cons 'lt v))
                          (recv: js (v) (cons 'js v))
                          (recv: tk (v) (cons 'tk v))
                          (recv: nt (v) (cons 'nt v))
                          (timeout: 2.0 'to))))
                nu)
               (fiber-yield)
               (fiber-notify-one! nt)))
            (test-equal '(nt . #t) res))
          (fiber-oneshot-send! tg #t)
          (fiber-await tsk)
          (fiber-oneshot-send! jsg #t)
          (fiber-join-set-join-next! js))))

     ;; 19. Deterministic priority-ordered `(biased:)` in `fiber-select` & `fiber-select-ops`
     (let ((hi (make-fiber-channel 32))
           (mid (make-fiber-channel 32))
           (lo (make-fiber-channel 32)))
       ;; Fill all 3 channels: biased select MUST drain `hi` completely before `mid`, then `lo`!
       (let fill ((i 0))
         (if (fx< i 16)
             (begin
               (fiber-send! hi i)
               (fiber-send! mid i)
               (fiber-send! lo i)
               (fill (fx+ i 1)))))
       ;; 16 polls MUST ALL pick arm 0 (`hi`)!
       (let chk ((i 0))
         (if (fx< i 16)
             (begin
               (test-equal (cons 'hi i)
                           (fiber-select
                             (biased:)
                             (recv: hi (v) (cons 'hi v))
                             (recv: mid (v) (cons 'mid v))
                             (recv: lo (v) (cons 'lo v))
                             (default: 'empty)))
               (chk (fx+ i 1)))))
       ;; Next 16 polls MUST ALL pick arm 1 (`mid`) via procedural `fiber-select-ops ... #t`!
       (let chk ((i 0))
         (if (fx< i 16)
             (begin
               (call-with-values
                (lambda ()
                  (fiber-select-ops (list (cons 'recv hi) (cons 'recv mid) (cons 'recv lo))
                                    #f #f #f #t))
                (lambda (idx val)
                  (test-equal 1 idx)
                  (test-equal i val)))
               (chk (fx+ i 1)))))
       ;; Next 16 polls MUST ALL pick arm 2 (`lo`), then hit default!
       (let chk ((i 0))
         (if (fx< i 16)
             (begin
               (test-equal (cons 'lo i)
                           (fiber-select
                             (biased:)
                             (recv: hi (v) (cons 'hi v))
                             (recv: mid (v) (cons 'mid v))
                             (recv: lo (v) (cons 'lo v))
                             (default: 'empty)))
               (chk (fx+ i 1)))))
       (test-equal 'empty
                   (fiber-select
                     (biased:)
                     (recv: hi (v) (cons 'hi v))
                     (recv: mid (v) (cons 'mid v))
                     (recv: lo (v) (cons 'lo v))
                     (default: 'empty)))
       ;; Shutdown-priority pattern: cancelled token arm 0 ALWAYS beats saturated work channel!
       (let ((stop (make-fiber-cancel-token)))
         (fiber-send! lo 'work-1)
         (fiber-send! lo 'work-2)
         (fiber-cancel-token-cancel! stop)
         (let chk ((i 0))
           (if (fx< i 10)
               (begin
                 (test-equal 'stopped
                             (fiber-select
                               (biased:)
                               (recv: stop (_) 'stopped)
                               (recv: lo (v) v)))
                 (chk (fx+ i 1)))))
         (test-equal 'work-1 (fiber-try-recv! lo 'missing))
         (test-equal 'work-2 (fiber-try-recv! lo 'missing)))
       ;; Blocking biased select with timeout: wakes cleanly on arm 1 when arm 0 stays empty
       (let ((got 'unset)
             (ready (make-fiber-oneshot)))
         (with-nursery
          (lambda (nu)
            (fiber-spawn
             (lambda ()
               (fiber-oneshot-send! ready #t)
               (set! got
                     (fiber-select
                       (biased:)
                       (recv: hi (v) (cons 'hi v))
                       (recv: mid (v) (cons 'mid v))
                       (timeout: 2.0 'to))))
             nu)
            (fiber-oneshot-recv! ready)
            (fiber-yield)
            (fiber-send! mid 'late-mid)))
         (test-equal '(mid . late-mid) got))))))

;;;============================================================================

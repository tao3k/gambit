;;;============================================================================

;;; File: "timers-and-select-sync.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fiber Ticker, Unbounded, Oneshot, Watch, Broadcast, & Cancel-Token Select Tests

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
)))

;;;============================================================================

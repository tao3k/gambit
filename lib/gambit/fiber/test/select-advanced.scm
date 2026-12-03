;;;============================================================================

;;; File: "select-advanced.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Task, Promise, Latch, Join-Set, Notify, & Biased fiber-select Tests

(run-fibers
 (lambda ()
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
         (test-equal '(mid . late-mid) got)))))

;;;============================================================================

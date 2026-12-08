;;;============================================================================
;;; Linearizable Nursery Close CAS & Zero-Capture Continuable-Exception Parity

(let ()
  ;; 1. with-finally preserves continuable exceptions (bare, inside prompt,
  ;;    outside prompt trampoline, inside run-fibers, and with outer effect
  ;;    suspend/resume inside the exception handler) without premature cleanup.
  (let ((c-bare 0) (mid-bare -1))
    (let ((res
           (with-exception-handler
            (lambda (e) (set! mid-bare c-bare) (fx+ e 100))
            (lambda ()
              (with-finally
               (lambda () (fx+ 1 (raise 42)))
               (lambda () (set! c-bare (fx+ c-bare 1))))))))
      (test-equal 143 res)
      (test-equal 0 mid-bare)
      (test-equal 1 c-bare)))

  (let ((c-in 0) (c-out 0))
    (test-equal 143
      (call-with-continuation-prompt
       (lambda ()
         (with-exception-handler
          (lambda (e) (fx+ e 100))
          (lambda ()
            (with-finally
             (lambda () (fx+ 1 (raise 42)))
             (lambda () (set! c-in (fx+ c-in 1)))))))))
    (test-equal 1 c-in)

    (test-equal 143
      (with-exception-handler
       (lambda (e) (fx+ e 100))
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (with-finally
             (lambda () (fx+ 1 (raise 42)))
             (lambda () (set! c-out (fx+ c-out 1)))))))))
    (test-equal 1 c-out))

  ;; Continuable exception inside run-fibers + outer effect suspend/resume in handler
  (let ((e-ask (make-effect 'finally-eh-ask))
        (c-fib 0) (mid-fib -1))
    (let ((res
           (run-fibers
            (lambda ()
              (with-handler ((e-ask (k v) (resume k (fx+ v 10))))
                (with-exception-handler
                 (lambda (e)
                   (let ((ans (perform e-ask e)))
                     (set! mid-fib c-fib)
                     ans))
                 (lambda ()
                   (with-finally
                    (lambda ()
                      (fiber-yield)
                      (fx+ 1 (raise 32)))
                    (lambda () (set! c-fib (fx+ c-fib 1))))))))
            workers: (max 2 (min 4 (##current-vm-processor-count))))))
      (test-equal 43 res)
      (test-equal 0 mid-fib)
      (test-equal 1 c-fib)))

  ;; 2. with-finally runs strictly once BEFORE an escaping with-exception-catcher
  ;;    (bare, inside prompt, and outside prompt).
  (let ((c-esc 0) (saw-esc -1))
    (let ((res
           (with-exception-catcher
            (lambda (e) (set! saw-esc c-esc) e)
            (lambda ()
              (call-with-continuation-prompt
               (lambda ()
                 (with-finally
                  (lambda () (raise 'esc-boom))
                  (lambda () (set! c-esc (fx+ c-esc 1))))))))))
      (test-equal 'esc-boom res)
      (test-equal 1 saw-esc)
      (test-equal 1 c-esc)))

  ;; 3. with-nursery preserves continuable exceptions (nursery stays live and
  ;;    uncancelled while body resumes) AND preserves 0/1/N multi-value returns.
  (let ((saw-live #f) (child-ran #f))
    (let ((res
           (run-fibers
            (lambda ()
              (with-exception-handler
               (lambda (e) (fx+ e 100))
               (lambda ()
                 (with-nursery
                  (lambda (n)
                    (fiber-spawn (lambda () (fiber-yield) (set! child-ran #t)) n)
                    (let ((x (raise 42)))
                      (set! saw-live (not (nursery-cancelled? n)))
                      (fx+ 1 x)))))))
            workers: (max 2 (min 4 (##current-vm-processor-count))))))
      (test-equal 143 res)
      (test-equal #t saw-live)
      (test-equal #t child-ran)))

  (let ((mv0 #f) (mv3 #f))
    (run-fibers
     (lambda ()
       (set! mv0 (call-with-values (lambda () (with-nursery (lambda (n) (values)))) list))
       (set! mv3 (call-with-values (lambda () (with-nursery (lambda (n) (values 1 2 3)))) list)))
     workers: (max 2 (min 4 (##current-vm-processor-count))))
    (test-equal '() mv0)
    (test-equal '(1 2 3) mv3))

  ;; 4. with-nursery escaping exception joins all children and seals nursery closed
  ;;    BEFORE the enclosing with-exception-catcher body runs.
  (let ((child-done (make-atomic-fxbox 0))
        (catcher-saw (make-atomic-fxbox -1))
        (leaked-n #f)
        (post-rejected #f))
    (let ((caught
           (run-fibers
            (lambda ()
              (with-exception-catcher
               (lambda (e)
                 (atomic-fxbox-set! catcher-saw (atomic-fxbox-ref child-done))
                 (set! post-rejected
                   (with-exception-catcher
                    (lambda (_) #t)
                    (lambda () (fiber-spawn (lambda () #!void) leaked-n) #f)))
                 e)
               (lambda ()
                 (with-nursery
                  (lambda (n)
                    (set! leaked-n n)
                    (fiber-spawn
                     (lambda ()
                       (let loop ((i 0))
                         (if (fx< i 20) (begin (fiber-yield) (loop (fx+ i 1)))))
                       (atomic-fxbox-set! child-done 1))
                     n)
                    (raise 'parent-escape))))))
            workers: (max 2 (min 4 (##current-vm-processor-count))))))
      (test-equal 'parent-escape caught)
      (test-equal 1 (atomic-fxbox-ref child-done))
      (test-equal 1 (atomic-fxbox-ref catcher-saw))
      (test-equal #t (nursery-cancelled? leaked-n))
      (test-equal #t post-rejected)))

  ;; 5. Adversarial multi-core nursery close-vs-spawn TOCTOU stress test:
  ;;    persistent attacker fibers race (fiber-spawn ... n) against %nursery-teardown!
  ;;    across adaptive P cores; linearizable non-zero active CAS guarantees 0 orphans.
  (let* ((p (max 2 (min 8 (##current-vm-processor-count))))
         (rounds 6000)
         (orphans (make-atomic-fxbox 0))
         (spawn-ok (make-atomic-fxbox 0))
         (spawn-err (make-atomic-fxbox 0))
         (ch (make-fiber-channel 1)))
    (run-fibers
     (lambda ()
       (let spawn-att ((k 0))
         (if (fx< k (max 2 (fxarithmetic-shift-right p 1)))
             (begin
               (fiber-spawn
                (lambda ()
                  (let loop ()
                    (let ((pair (fiber-recv! ch)))
                      (if (pair? pair)
                          (let ((n (car pair))
                                (ret (cdr pair)))
                            (with-exception-catcher
                             (lambda (_) (atomic-fxbox+/fetch! spawn-err 1))
                             (lambda ()
                               (fiber-spawn
                                (lambda ()
                                  (atomic-fxbox+/fetch! spawn-ok 1)
                                  (if (fx= (atomic-fxbox-ref ret) 1)
                                      (atomic-fxbox+/fetch! orphans 1)))
                                n)))
                            (loop)))))))
               (spawn-att (fx+ k 1)))))
       (fiber-yield)
       (let loop ((i 0))
         (if (fx< i rounds)
             (let ((ret (make-atomic-fxbox 0)))
               (with-nursery
                (lambda (n)
                  (fiber-send! ch (cons n ret))))
               (atomic-fxbox-set! ret 1)
               (loop (fx+ i 1)))))
       (fiber-channel-close! ch))
     workers: p)
    (test-equal 0 (atomic-fxbox-ref orphans))
    (test-equal rounds (fx+ (atomic-fxbox-ref spawn-ok) (atomic-fxbox-ref spawn-err)))))

;;;============================================================================
;;; Strict LIFO Transactional Exception Unwinding for with-finally & with-nursery

(let ()
  ;; 1. Inside a prompt under with-exception-catcher: inner dynamic-wind
  ;;    after-thunk MUST execute strictly before inner/outer with-finally,
  ;;    followed by outer dynamic-wind after-thunk.
  (let ((pt (make-continuation-prompt-tag 'lifo-wf-pt))
        (log '()))
    (test-equal '(caught lifo-boom)
      (with-exception-catcher
       (lambda (e) (list 'caught e))
       (lambda ()
         (dynamic-wind
           (lambda () #!void)
           (lambda ()
             (call-with-continuation-prompt
              (lambda ()
                (with-finally
                 (lambda ()
                   (with-finally
                    (lambda ()
                      (dynamic-wind
                        (lambda () #!void)
                        (lambda () (raise 'lifo-boom))
                        (lambda () (set! log (cons 'inner-dw log)))))
                    (lambda () (set! log (cons 'inner-wf log)))))
                 (lambda () (set! log (cons 'outer-wf log)))))
              pt))
           (lambda () (set! log (cons 'outer-dw log)))))))
    (test-equal '(inner-dw inner-wf outer-wf outer-dw) (reverse log)))

  ;; 2. Bare (no prompt) with-finally under with-exception-catcher: same LIFO.
  (let ((log '()))
    (test-equal 'bare-lifo-boom
      (with-exception-catcher
       (lambda (e) e)
       (lambda ()
         (with-finally
          (lambda ()
            (with-finally
             (lambda ()
               (dynamic-wind
                 (lambda () #!void)
                 (lambda () (raise 'bare-lifo-boom))
                 (lambda () (set! log (cons 'inner-dw log)))))
             (lambda () (set! log (cons 'inner-wf log)))))
          (lambda () (set! log (cons 'outer-wf log)))))))
    (test-equal '(inner-dw inner-wf outer-wf) (reverse log)))

  ;; 3. Continuable with-exception-handler: zero premature dw or wf cleanup.
  (let ((pt (make-continuation-prompt-tag 'lifo-cont-pt))
        (log '()))
    (test-equal '(cont sig ())
      (with-exception-handler
       (lambda (e) (list 'cont e (reverse log)))
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (with-finally
             (lambda ()
               (dynamic-wind
                 (lambda () #!void)
                 (lambda () (raise 'sig))
                 (lambda () (set! log (cons 'dw log)))))
             (lambda () (set! log (cons 'wf log)))))
          pt))))
    (test-equal '(dw wf) (reverse log)))

  ;; 4. with-nursery inside run-fibers: inner dynamic-wind after-thunk runs
  ;;    before nursery teardown completes and before outer catcher receives error.
  (let ((log '()))
    (test-equal 'nursery-lifo-boom
      (run-fibers
       (lambda ()
         (with-exception-catcher
          (lambda (e) e)
          (lambda ()
            (with-nursery
             (lambda (n)
               (fiber-spawn (lambda () (fiber-yield) #!void) n)
               (dynamic-wind
                 (lambda () #!void)
                 (lambda () (raise 'nursery-lifo-boom))
                 (lambda () (set! log (cons 'inner-dw log)))))))))
       workers: (max 2 (min 4 (##current-vm-processor-count)))))
    (test-equal '(inner-dw) (reverse log)))

  ;; 5. Bare with-finally escaped by an unprompted call/1cc (empty prompt stack)
  ;;    MUST execute cleanup strictly once and leave no guard frames behind.
  (let ((fin 0)
        (saved #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (let ((r (call/1cc (lambda (k) (set! saved k) 'cap))))
      (if (eq? r 'cap)
          (with-finally
           (lambda () (saved 'escaped-wf))
           (lambda () (set! fin (fx+ fin 1))))
          (begin
            (test-equal 'escaped-wf r)
            (test-equal 1 fin)
            (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))))

  ;; 6. Bare with-nursery escaped by an unprompted call/1cc (empty prompt stack)
  ;;    MUST cancel the nursery and join all child fibers before escape returns.
  (let ((child-done (make-atomic-fxbox 0))
        (leaked-n #f)
        (saved #f))
    (test-equal '(escaped-nursery 1 #t)
      (run-fibers
       (lambda ()
         (let ((res (call/1cc (lambda (k) (set! saved k) 'cap))))
           (if (eq? res 'cap)
               (with-nursery
                (lambda (n)
                  (set! leaked-n n)
                  (fiber-spawn
                   (lambda ()
                     (let loop ((i 0))
                       (if (fx< i 20)
                           (begin (fiber-yield) (loop (fx+ i 1)))))
                     (atomic-fxbox-set! child-done 1))
                   n)
                  (saved 'escaped-nursery)))
               (list res (atomic-fxbox-ref child-done) (nursery-cancelled? leaked-n)))))
       workers: (max 2 (min 4 (##current-vm-processor-count))))))

  ;; 7. Scoped tail capability confinement across fibers: a child fiber spawned
  ;;    inside call-with-tail-capability MUST be rejected while the owning fiber
  ;;    retains access across yields and carrier-thread migrations.
  (test-equal '(child-rejected 123)
    (run-fibers
     (lambda ()
       (call-with-tail-capability
        (lambda (x) (fx+ x 100))
        (lambda (cap)
          (let ((child-res (box #f)))
            (with-nursery
             (lambda (n)
               (fiber-spawn
                (lambda ()
                  (set-box! child-res
                    (with-exception-catcher
                     (lambda (e) 'child-rejected)
                     (lambda () (perform-cap cap 1)))))
                n)))
            (let loop ((i 0))
              (if (fx< i 20)
                  (begin (fiber-yield) (loop (fx+ i 1)))))
            (list (unbox child-res) (perform-cap cap 23))))))
     workers: (max 2 (min 4 (##current-vm-processor-count)))))

  ;; 8. with-finally captured under a non-escaping top-level handler and later
  ;;    resumed with resume-with-exception under an escaping catcher MUST unwind
  ;;    in strict LIFO order (inner dynamic-wind after-thunk before finally).
  (let ((eff (make-effect 'wf-lifo-rwe))
        (log '())
        (saved-k #f))
    (with-handler ((eff (k v) (set! saved-k k) 'susp))
      (with-finally
       (lambda ()
         (dynamic-wind
           (lambda () #!void)
           (lambda () (perform eff 1))
           (lambda () (set! log (cons 'inner-dw log)))))
       (lambda () (set! log (cons 'inner-wf log)))))
    (test-equal 'rwe-boom
      (with-exception-catcher
       (lambda (e) e)
       (lambda () (resume-with-exception saved-k 'rwe-boom))))
    (test-equal '(inner-dw inner-dw inner-wf) (reverse log)))

  ;; 9. Structured dynamic-thread context propagation: nursery child fibers inherit
  ;;    enclosing tail: handlers and continuation marks across yields/migrations,
  ;;    reject parent suspending perform cleanly, support child-local suspending
  ;;    handlers, and leave zero leaked marks/handlers on sibling or later fibers.
  (let* ((e-cfg (make-effect 'fib-ctx-cfg))
         (e-susp (make-effect 'fib-ctx-susp))
         (e-local (make-effect 'fib-ctx-local))
         (sum (make-atomic-fxbox 0))
         (susp-rej (make-atomic-fxbox 0))
         (leaks (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       (with-handler ((tail: e-cfg (x) (fx+ x 10)))
         (with-handler ((e-susp (k v) (resume k v)))
           (with-continuation-mark 'fib-trace 'tr-77
             (with-nursery
              (lambda (n)
                (let loop ((i 0))
                  (if (fx< i 16)
                      (begin
                        (fiber-spawn
                         (lambda ()
                           (fiber-yield)
                           (let ((mk (continuation-mark-set-first (current-continuation-marks) 'fib-trace #f))
                                 (lv (with-handler ((e-local (k v) (resume k (fx+ v 1))))
                                       (perform e-local 1))))
                             (atomic-fxbox+/fetch!
                              sum
                              (fx+ (perform e-cfg lv) (if (eq? mk 'tr-77) 100 0))))
                           (with-exception-catcher
                            (lambda (e) (if (error-exception? e) (atomic-fxbox+/fetch! susp-rej 1)))
                            (lambda () (perform e-susp 1))))
                         n)
                        (loop (fx+ i 1))))))))))
       ;; Outside the handler/mark scope, newly spawned fibers must observe 0 leaks!
       (with-nursery
        (lambda (n)
          (let loop ((i 0))
            (if (fx< i 16)
                (begin
                  (fiber-spawn
                   (lambda ()
                     (fiber-yield)
                     (if (continuation-mark-set-first (current-continuation-marks) 'fib-trace #f)
                         (atomic-fxbox+/fetch! leaks 1))
                     (with-exception-catcher
                      (lambda (_) #!void)
                      (lambda () (perform e-cfg 1) (atomic-fxbox+/fetch! leaks 1))))
                   n)
                  (loop (fx+ i 1))))))))
     workers: (max 2 (min 4 (##current-vm-processor-count))))
    (test-equal (* 16 112) (atomic-fxbox-ref sum))
    (test-equal 16 (atomic-fxbox-ref susp-rej))
    (test-equal 0 (atomic-fxbox-ref leaks)))

  ;; 10. Fiber-native parallel context abort coherency: a child fiber running
  ;;     under inherited tail: handler + mark that raises an uncaught exception
  ;;     MUST keep inherited context live during its inner dynamic-wind after-thunk,
  ;;     propagate the error cleanly out of the nursery, and leave zero leaked
  ;;     context on carrier workers for subsequent clean fibers.
  (let* ((e-abort (make-effect 'fib-pctx-abort-cfg))
         (after-obs (box #f))
         (leaks (make-atomic-fxbox 0)))
    (test-equal 'child-pctx-boom
      (run-fibers
       (lambda ()
         (let ((caught
                (with-exception-catcher
                 (lambda (e) e)
                 (lambda ()
                   (with-handler ((tail: e-abort (x) (fx+ x 50)))
                     (with-continuation-mark 'abort-mk 'mk-live
                       (with-nursery
                        (lambda (n)
                          (fiber-spawn
                           (lambda ()
                             (fiber-yield)
                             (dynamic-wind
                               (lambda () #!void)
                               (lambda () (raise 'child-pctx-boom))
                               (lambda ()
                                 (set-box! after-obs
                                   (list (perform e-abort 7)
                                         (continuation-mark-set-first
                                          (current-continuation-marks) 'abort-mk #f))))))
                           n)))))))))
           (with-nursery
            (lambda (n)
              (let loop ((i 0))
                (if (fx< i 16)
                    (begin
                      (fiber-spawn
                       (lambda ()
                         (if (continuation-mark-set-first (current-continuation-marks) 'abort-mk #f)
                             (atomic-fxbox+/fetch! leaks 1))
                         (with-exception-catcher
                          (lambda (_) #!void)
                          (lambda () (perform e-abort 1) (atomic-fxbox+/fetch! leaks 1))))
                       n)
                      (loop (fx+ i 1)))))))
           caught))
       workers: (max 2 (min 4 (##current-vm-processor-count)))))
    (test-equal '(57 mk-live) (unbox after-obs))
    (test-equal 0 (atomic-fxbox-ref leaks)))

  ;; 11. Carrier %tc-state recycling under alternating contexts, interleaved yields,
  ;;     scoped tail-capability exit, and fused fiber-recv! full-ring sender wakeups:
  ;;     reused %tc-state slots MUST never leak prior marks/handlers, never alias
  ;;     yielded fibers, and never resurrect exited capabilities.
  (let* ((e-a (make-effect 'tc-rec-a))
         (e-b (make-effect 'tc-rec-b))
         (ok-a (make-atomic-fxbox 0))
         (ok-b (make-atomic-fxbox 0))
         (leaks (make-atomic-fxbox 0))
         (ch-sum (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       ;; Phase 1: Populate and recycle carrier %tc-state slots with context A + yields + cap
       (with-handler ((tail: e-a (x) (fx+ x 1)))
         (with-continuation-mark 'rec-mk 'ctx-a
           (with-nursery
            (lambda (n)
              (let loop ((i 0))
                (if (fx< i 64)
                    (begin
                      (fiber-spawn
                       (lambda ()
                         (let ((leaked-cap #f))
                           (call-with-tail-capability
                            (lambda (v) (fx+ v 10))
                            (lambda (c)
                              (set! leaked-cap c)
                              (if (fx= (fxand i 3) 0) (fiber-yield))
                              (perform-cap c 1)))
                           (with-exception-catcher
                            (lambda (_) #!void)
                            (lambda () (perform-cap leaked-cap 1) (atomic-fxbox+/fetch! leaks 1))))
                         (if (and (fx= (perform e-a 4) 5)
                                  (eq? (continuation-mark-set-first (current-continuation-marks) 'rec-mk #f) 'ctx-a))
                             (atomic-fxbox+/fetch! ok-a 1)))
                       n)
                      (loop (fx+ i 1)))))))))
       ;; Phase 2: Reuse recycled %tc-state slots under context B — e-a & ctx-a MUST NOT leak!
       (with-handler ((tail: e-b (x) (fx+ x 10)))
         (with-continuation-mark 'rec-mk 'ctx-b
           (with-nursery
            (lambda (n)
              (let loop ((i 0))
                (if (fx< i 64)
                    (begin
                      (fiber-spawn
                       (lambda ()
                         (if (fx= (fxand i 1) 0) (fiber-yield))
                         (with-exception-catcher
                          (lambda (_) #!void)
                          (lambda () (perform e-a 1) (atomic-fxbox+/fetch! leaks 1)))
                         (if (and (fx= (perform e-b 5) 15)
                                  (eq? (continuation-mark-set-first (current-continuation-marks) 'rec-mk #f) 'ctx-b))
                             (atomic-fxbox+/fetch! ok-b 1)))
                       n)
                      (loop (fx+ i 1)))))))))
       ;; Phase 3: Fused fiber-recv! full-ring sender park/wakeup stress across 4 cap=4 channels
       (with-nursery
        (lambda (n)
          (let ploop ((p 0))
            (if (fx< p 4)
                (let ((ch (make-fiber-channel 4)))
                  (fiber-spawn
                   (lambda ()
                     (let sloop ((i 0))
                       (if (fx< i 200)
                           (begin (fiber-send! ch 1) (sloop (fx+ i 1))))))
                   n)
                  (fiber-spawn
                   (lambda ()
                     (let rloop ((i 0) (s 0))
                       (if (fx< i 200)
                           (rloop (fx+ i 1) (fx+ s (fiber-recv! ch)))
                           (atomic-fxbox+/fetch! ch-sum s))))
                   n)
                  (ploop (fx+ p 1))))))))
     workers: (max 2 (min 4 (##current-vm-processor-count))))
    (test-equal 64 (atomic-fxbox-ref ok-a))
    (test-equal 64 (atomic-fxbox-ref ok-b))
    (test-equal 0 (atomic-fxbox-ref leaks))
    (test-equal 800 (atomic-fxbox-ref ch-sum)))

  ;; 12. Direct R1 multi-value preservation across with-finally, lock wrappers,
  ;;     and with-nursery (both bare and inside a continuation prompt).
  (let ()
    (define (vals->list thunk) (call-with-values thunk list))
    (let ((m (make-fiber-mutex))
          (s (make-fiber-semaphore 2))
          (rw (make-fiber-rwlock))
          (pt (make-continuation-prompt-tag 'mv-pt))
          (fin 0))
      (run-fibers
       (lambda ()
         (for-each
          (lambda (wrap)
            (test-equal '() (vals->list (lambda () (wrap (lambda () (values))))))
            (test-equal '(7) (vals->list (lambda () (wrap (lambda () 7)))))
            (test-equal '(1 2 3) (vals->list (lambda () (wrap (lambda () (values 1 2 3))))))
            (call-with-continuation-prompt
             (lambda ()
               (test-equal '() (vals->list (lambda () (wrap (lambda () (values))))))
               (test-equal '(9) (vals->list (lambda () (wrap (lambda () 9)))))
               (test-equal '(4 5 6) (vals->list (lambda () (wrap (lambda () (values 4 5 6)))))))
             pt))
          (list
           (lambda (th) (with-finally th (lambda () (set! fin (fx+ fin 1)))))
           (lambda (th) (with-fiber-mutex m th))
           (lambda (th) (with-fiber-semaphore s th))
           (lambda (th) (with-fiber-read-lock rw th))
           (lambda (th) (with-fiber-write-lock rw th))
           (lambda (th) (with-nursery (lambda (n) (th)))))))
       workers: 1)
      (test-equal 6 fin)
      (test-equal #f (fiber-mutex-locked? m))
      (test-equal 2 (fiber-semaphore-available-permits s))
      (test-equal 0 (fiber-rwlock-reader-count rw))
      (test-equal #f (fiber-rwlock-write-locked? rw))))

  ;; 13. Escaping-EH recognition & strict LIFO unwind inside detached fibers,
  ;;     nursery children, and zero-capture fiber-async tasks.
  (let ((det-log (box '()))
        (child-log (box '()))
        (async-log (box '()))
        (esc-checks (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       (let ((gate (make-fiber-oneshot)))
         (fiber-spawn
          (lambda ()
            (if (srfi/226#%mc-escaping-eh? (##current-exception-handler))
                (atomic-fxbox+/fetch! esc-checks 1))
            (with-finally
             (lambda ()
               (if (srfi/226#%mc-escaping-eh? (##current-exception-handler))
                   (atomic-fxbox+/fetch! esc-checks 1))
               (dynamic-wind
                 (lambda () #!void)
                 (lambda () (raise 'det-boom))
                 (lambda () (set-box! det-log (cons 'dw (unbox det-log))))))
             (lambda ()
               (set-box! det-log (cons 'wf (unbox det-log)))
               (fiber-oneshot-send! gate #t)))))
         (fiber-oneshot-recv! gate))
       (test-equal 'child-boom
         (with-exception-catcher
          (lambda (e) e)
          (lambda ()
            (with-nursery
             (lambda (n)
               (if (srfi/226#%mc-escaping-eh? (##current-exception-handler))
                   (atomic-fxbox+/fetch! esc-checks 1))
               (fiber-spawn
                (lambda ()
                  (if (srfi/226#%mc-escaping-eh? (##current-exception-handler))
                      (atomic-fxbox+/fetch! esc-checks 1))
                  (with-finally
                   (lambda ()
                     (dynamic-wind
                       (lambda () #!void)
                       (lambda () (raise 'child-boom))
                       (lambda () (set-box! child-log (cons 'dw (unbox child-log))))))
                   (lambda () (set-box! child-log (cons 'wf (unbox child-log))))))
                n))))))
       ;; Zero-capture fiber-async: escaping handler + inner dynamic-wind/with-finally LIFO
       ;; and concurrent fiber-task-abort! must never poison the enclosing nursery.
       (let ((t-err (fiber-async
                     (lambda ()
                       (if (srfi/226#%mc-escaping-eh? (##current-exception-handler))
                           (atomic-fxbox+/fetch! esc-checks 1))
                       (with-finally
                        (lambda ()
                          (dynamic-wind
                            (lambda () #!void)
                            (lambda () (raise 'async-lifo-boom))
                            (lambda () (set-box! async-log (cons 'dw (unbox async-log))))))
                        (lambda () (set-box! async-log (cons 'wf (unbox async-log)))))))))
         (test-equal 'async-lifo-boom
           (with-exception-catcher (lambda (e) e) (lambda () (fiber-await t-err)))))
       (test-equal 'nursery-clean
         (with-nursery
          (lambda (n)
            (let* ((ready (make-fiber-oneshot))
                   (go (make-fiber-oneshot))
                   (t (fiber-async
                       (lambda ()
                         (fiber-oneshot-send! ready #t)
                         (fiber-oneshot-recv! go)
                         (raise 'late-boom-after-abort))
                       n)))
              (fiber-oneshot-recv! ready)
              (test-equal #t (fiber-task-abort! t 'cancelled))
              (fiber-oneshot-send! go #t)
              'nursery-clean)))))
     workers: (max 2 (min 4 (##current-vm-processor-count))))
    (test-equal 5 (atomic-fxbox-ref esc-checks))
    (test-equal '(dw wf) (reverse (unbox det-log)))
    (test-equal '(dw wf) (reverse (unbox child-log)))
    (test-equal '(dw wf) (reverse (unbox async-log))))

  ;; 14. Single-atomic 3-way semaphore closed precedence over count=0 and
  ;;     lock-free nursery-cancel-channel Dekker close stress under SMP.
  (let ((s (make-fiber-semaphore 5)))
    (fiber-semaphore-close! s)
    (test-equal #f (fiber-semaphore-try-acquire! s 0))
    (test-equal 'closed-err
      (with-exception-catcher (lambda (e) 'closed-err)
        (lambda () (fiber-semaphore-acquire! s 0))))
    (test-equal 'to-closed (fiber-semaphore-acquire-timeout! s 0.01 0 'to-closed)))
  (let ((unclosed (make-atomic-fxbox 0)))
    (run-fibers
     (lambda ()
       (let loop ((i 0))
         (if (fx< i 120)
             (let ((cbox (box #f)))
               (with-nursery
                (lambda (n)
                  (fiber-spawn
                   (lambda ()
                     (set-box! cbox (nursery-cancel-channel n)))
                   n)))
               (let ((ch (unbox cbox)))
                 (if (and ch (not (fiber-channel-closed? ch)))
                     (atomic-fxbox+/fetch! unclosed 1)))
               (loop (fx+ i 1))))))
     workers: (max 2 (min 4 (##current-vm-processor-count))))
    (test-equal 0 (atomic-fxbox-ref unclosed))))

;;;============================================================================

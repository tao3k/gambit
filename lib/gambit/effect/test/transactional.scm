;;;============================================================================

;;; File: "transactional.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================
;;; Two-Phase Split Winding & Fault-Safe Generator Resumption Under Bare
;;; Dynamic-Wind and Multi-Core SMP

(let ()
  ;; 1. Fast-path generator resumed from bare dynamic-wind when target
  ;;    before-thunk raises: MUST route to current caller catcher (never
  ;;    time-travel to first call site), transition cleanly to DONE (#!eof),
  ;;    and leak 0 frames onto st.mc.
  (let* ((boom? #f)
         (orig-hits 0)
         (g (make-generator
             (lambda ()
               (dynamic-wind
                 (lambda () (if boom? (raise 'gen-before-boom)))
                 (lambda () (perform yield 1) (perform yield 2))
                 (lambda () #!void)))))
         (v1 (with-exception-catcher
              (lambda (e) (set! orig-hits (fx+ orig-hits 1)) (list 'orig e))
              (lambda () (g)))))
    (test-equal 1 v1)
    (set! boom? #t)
    (let ((mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
      (test-equal '(caller2 gen-before-boom)
        (with-exception-catcher
         (lambda (e) (list 'caller2 e))
         (lambda ()
           (dynamic-wind
             (lambda () #!void)
             (lambda () (g))
             (lambda () #!void)))))
      (test-equal 0 orig-hits)
      (test-equal #!eof (g))
      (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))

  ;; 2. Slow-path generator (yield inside nested prompt) resumed from bare
  ;;    dynamic-wind when target before-thunk raises: same routing & DONE safety.
  (let* ((pt (make-continuation-prompt-tag 'gen-slow-inner))
         (boom? #f)
         (orig-hits 0)
         (g (make-generator
             (lambda ()
               (call-with-continuation-prompt
                (lambda ()
                  (dynamic-wind
                    (lambda () (if boom? (raise 'gen-slow-before-boom)))
                    (lambda () (perform yield 10) (perform yield 20))
                    (lambda () #!void)))
                pt))))
         (v1 (with-exception-catcher
              (lambda (e) (set! orig-hits (fx+ orig-hits 1)) (list 'orig e))
              (lambda () (g)))))
    (test-equal 10 v1)
    (set! boom? #t)
    (let ((mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
      (test-equal '(caller2 gen-slow-before-boom)
        (with-exception-catcher
         (lambda (e) (list 'caller2 e))
         (lambda ()
           (dynamic-wind
             (lambda () #!void)
             (lambda () (g))
             (lambda () #!void)))))
      (test-equal 0 orig-hits)
      (test-equal #!eof (g))
      (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))

  ;; 3. Caller bare dynamic-wind after-thunk raises during generator resume
  ;;    (both without and with target before-thunk): MUST transition generator
  ;;    cleanly to DONE (#!eof) and leak 0 frames onto st.mc.
  (let* ((g1 (make-generator (lambda () (perform yield 1) (perform yield 2))))
         (g2 (make-generator
              (lambda ()
                (dynamic-wind
                  (lambda () #!void)
                  (lambda () (perform yield 3) (perform yield 4))
                  (lambda () #!void)))))
         (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (test-equal 1 (g1))
    (test-equal 'after1
      (with-exception-catcher
       (lambda (e) e)
       (lambda ()
         (dynamic-wind (lambda () #!void) (lambda () (g1)) (lambda () (raise 'after1))))))
    (test-equal #!eof (g1))
    (test-equal 3 (g2))
    (test-equal 'after2
      (with-exception-catcher
       (lambda (e) e)
       (lambda ()
         (dynamic-wind (lambda () #!void) (lambda () (g2)) (lambda () (raise 'after2))))))
    (test-equal #!eof (g2))
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  ;; 4. Two-sided bare dynamic-wind effect resume: caller after-thunk raises
  ;;    while target also has a pending before-thunk -> 0 leaked st.mc frames.
  (let* ((eff (make-effect 'two-sided-eff))
         (sk #f)
         (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (with-handler ((eff (k x) (set! sk k) 'cap))
      (dynamic-wind
        (lambda () #!void)
        (lambda () (perform eff 1))
        (lambda () #!void)))
    (test-equal 'eff-caller-after
      (with-exception-catcher
       (lambda (e) e)
       (lambda ()
         (dynamic-wind
           (lambda () #!void)
           (lambda () (resume sk 99))
           (lambda () (raise 'eff-caller-after))))))
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  ;; 5. Suspending outer effect inside caller after-thunk during generator
  ;;    resume MUST NOT prematurely abort the generator.
  (let* ((eff (make-effect 'susp-caller-after))
         (g (make-generator
             (lambda ()
               (dynamic-wind
                 (lambda () #!void)
                 (lambda () (perform yield 10) (perform yield 20))
                 (lambda () #!void))))))
    (test-equal 10 (g))
    (test-equal 20
      (with-handler ((eff (k x) (resume k (fx+ x 1))))
        (dynamic-wind
          (lambda () #!void)
          (lambda () (g))
          (lambda () (perform eff 5)))))
    (test-equal #!eof (g)))

  ;; 6. Adaptive-P SMP torture: concurrent threads exercising bare-dw generator
  ;;    before-thunk raises, caller after-thunk raises, and two-sided effect
  ;;    resumes under ##gc with strict zero st.mc leak verification.
  (let* ((num-threads (max 2 (min 8 (##current-vm-processor-count))))
         (rounds 25)
         (ok-count (make-atomic-fxbox 0))
         (threads
          (let loop ((t 0) (acc '()))
            (if (fx= t num-threads)
                acc
                (loop (fx+ t 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let rloop ((r 0) (good #t))
                             (if (fx< r rounds)
                                 (let* ((mc0 (length (srfi/226#%tc-mc (srfi/226#%tc-current))))
                                        (boom? #f)
                                        (g (make-generator
                                            (lambda ()
                                              (dynamic-wind
                                                (lambda () (if boom? (raise 'smp-gen-boom)))
                                                (lambda () (perform yield r) (perform yield (fx+ r 1)))
                                                (lambda () #!void)))))
                                        (v1 (g))
                                        (_ (set! boom? #t))
                                        (v2 (with-exception-catcher
                                             (lambda (e) e)
                                             (lambda ()
                                               (dynamic-wind
                                                 (lambda () #!void)
                                                 (lambda () (g))
                                                 (lambda () #!void)))))
                                        (v3 (g))
                                        (g2 (make-generator (lambda () (perform yield 1) (perform yield 2))))
                                        (_2 (g2))
                                        (v4 (with-exception-catcher
                                             (lambda (e) e)
                                             (lambda ()
                                               (dynamic-wind
                                                 (lambda () #!void)
                                                 (lambda () (g2))
                                                 (lambda () (raise 'smp-after-boom))))))
                                        (v5 (g2))
                                        (mc1 (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
                                   (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                   (rloop (fx+ r 1)
                                          (and good
                                               (fx= v1 r)
                                               (eq? v2 'smp-gen-boom)
                                               (eq? v3 #!eof)
                                               (eq? v4 'smp-after-boom)
                                               (eq? v5 #!eof)
                                               (fx= mc0 mc1))))
                                 (if good (atomic-fxbox+/fetch! ok-count 1)))))))
                       acc))))))
    (for-each thread-join! threads)
    (test-equal num-threads (atomic-fxbox-ref ok-count)))

  ;; 7. Transactional exception unwinding across chained tail handlers, tail
  ;;    capabilities, and prompts: inner dynamic-wind after-thunks MUST observe
  ;;    live enclosing handlers & capabilities before each outer layer cleans up.
  (let* ((eff (make-effect 'tx-tail-eff))
         (seen-eff #f)
         (seen-cap #f)
         (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (test-equal '(caught tx-chain-boom)
      (with-exception-catcher
       (lambda (e) (list 'caught e))
       (lambda ()
         (with-handler ((tail: eff (x) (list 'handled x)))
           (call-with-tail-capability
            (lambda (x) (list 'cap-ok x))
            (lambda (cap)
              (call-with-continuation-prompt
               (lambda ()
                 (dynamic-wind
                   (lambda () #!void)
                   (lambda () (raise 'tx-chain-boom))
                   (lambda ()
                     (set! seen-eff (perform eff 7))
                     (set! seen-cap (perform-cap cap 9)))))
               (make-continuation-prompt-tag 'tx-chain-pt))))))))
    (test-equal '(handled 7) seen-eff)
    (test-equal '(cap-ok 9) seen-cap)
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  ;; 8. Bare (no-prompt) tail handler & tail capability transactional unwind.
  (let* ((eff (make-effect 'tx-bare-eff))
         (seen-eff #f)
         (seen-cap #f))
    (test-equal 'bare-eff-boom
      (with-exception-catcher
       (lambda (e) e)
       (lambda ()
         (with-handler ((tail: eff (x) (fx* x 2)))
           (dynamic-wind
             (lambda () #!void)
             (lambda () (raise 'bare-eff-boom))
             (lambda () (set! seen-eff (perform eff 21))))))))
    (test-equal 42 seen-eff)
    (test-equal 'bare-cap-boom
      (with-exception-catcher
       (lambda (e) e)
       (lambda ()
         (call-with-tail-capability
          (lambda (x) (fx+ x 100))
          (lambda (cap)
            (dynamic-wind
              (lambda () #!void)
              (lambda () (raise 'bare-cap-boom))
              (lambda () (set! seen-cap (perform-cap cap 5)))))))))
    (test-equal 105 seen-cap))

  ;; 9. Bare call-with-tail-capability escaped by an unprompted call/1cc
  ;;    (empty prompt stack) MUST deactivate the capability before escape returns.
  (let ((leaked #f)
        (saved #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (let ((r (call/1cc (lambda (k) (set! saved k) 'cap))))
      (if (eq? r 'cap)
          (call-with-tail-capability
           (lambda (x) (list 'unexpected x))
           (lambda (c)
             (set! leaked c)
             (saved 'escaped-cap)))
          (begin
            (test-equal 'escaped-cap r)
            (test-equal #t
              (with-exception-catcher
               (lambda (e) (error-exception? e))
               (lambda () (perform-cap leaked 99) #f)))
            (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))))

  ;; 10. One-shot resume, multi-shot resume-multishot, and generator final return
  ;;     invoked inside call-with-continuation-barrier MUST preserve exact barrier
  ;;     linearity and leave zero leaked barrier tokens after exit.
  (let* ((eff1 (make-effect 'bar-eff-1s))
         (eff2 (make-effect 'bar-eff-ms))
         (k1 #f)
         (k2 #f)
         (b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
    (with-handler ((eff1 (k v) (set! k1 k) v))
      (fx+ 10 (perform eff1 0)))
    (test-equal 42 (call-with-continuation-barrier (lambda () (resume k1 32))))
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current))))
    (with-handler ((eff2 (k v) (set! k2 k) v))
      (fx* 2 (perform eff2 0)))
    (test-equal '(10 18)
      (call-with-continuation-barrier
       (lambda () (list (resume-multishot k2 5) (resume-multishot k2 9)))))
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current))))
    (let ((g (make-generator (lambda () (perform yield 1) 'done))))
      (test-equal 1 (g))
      (test-equal #!eof (call-with-continuation-barrier (lambda () (g))))
      (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current))))))

  ;; 11. resume-with-exception and resume-with-thunk across one-shot and promoted
  ;;     multi-shot effect continuations: executes inside suspended extent, runs
  ;;     inner dynamic-wind cleanup, enforces single consumption, and leaks 0 frames.
  (let* ((eff1 (make-effect 'rwe-caught))
         (eff2 (make-effect 'rwe-uncaught))
         (eff3 (make-effect 'rwe-multishot))
         (log1 '())
         (log2 '())
         (k2 #f)
         (k3 #f)
         (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    ;; 11a. Caught inside suspended extent with live continuation mark and dynamic-wind.
    (test-equal '(recovered (err-for 5) live-rwe-mk)
      (with-handler ((eff1 (k v) (resume-with-exception k (list 'err-for v))))
        (with-continuation-mark 'rwe-mk 'live-rwe-mk
          (with-exception-catcher
           (lambda (e)
             (list 'recovered e (continuation-mark-set-first (current-continuation-marks) 'rwe-mk)))
           (lambda ()
             (dynamic-wind
               (lambda () #!void)
               (lambda () (perform eff1 5))
               (lambda () (set! log1 (cons 'dw log1)))))))))
    (test-equal '(dw dw) log1)

    ;; 11b. Uncaught inside suspended extent: unwinds inner dynamic-wind, propagates
    ;;      exception to caller, and rejects double resume-with-exception.
    (with-handler ((eff2 (k v) (set! k2 k) 'suspended))
      (dynamic-wind
        (lambda () #!void)
        (lambda () (perform eff2 9))
        (lambda () (set! log2 (cons 'dw log2)))))
    (test-equal '(outer-caught fatal-rwe)
      (with-exception-catcher
       (lambda (e) (list 'outer-caught e))
       (lambda () (resume-with-exception k2 'fatal-rwe))))
    (test-equal '(dw dw) log2)
    (test-equal #t
      (with-exception-catcher
       (lambda (e) (and (consumed-continuation-error? e)
                        (eq? (consumed-continuation-error-continuation e) k2)))
       (lambda () (resume-with-exception k2 'again) #f)))

    ;; 11c. Promoted multi-shot continuation supports repeated resume-with-exception & resume-with-thunk.
    (with-handler ((eff3 (k v) (set! k3 k) 'suspended))
      (with-exception-catcher
       (lambda (e) (list 'caught-ms e))
       (lambda () (fx+ 100 (perform eff3 0)))))
    (test-equal 123 (resume-multishot k3 23))
    (test-equal '(caught-ms ms-rwe-boom) (resume-with-exception k3 'ms-rwe-boom))
    (test-equal 155 (resume-with-thunk k3 (lambda () 55)))
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  ;; 12. Scoped tail capability region confinement across OS threads and affine
  ;;     continuation transfer: foreign thread invocation MUST be rejected without
  ;;     corrupting the foreign thread's handlers, while resuming a suspended
  ;;     continuation on another thread transfers exclusive capability ownership.
  (let ((e-a (make-effect 'cap-reg-ea))
        (e-b (make-effect 'cap-reg-eb))
        (b-res #f))
    (with-handler ((tail: e-a () 'from-a))
      (call-with-tail-capability
       (lambda (x) (list 'bad-cross x))
       (lambda (cap)
         (let ((tb (make-thread
                    (lambda ()
                      (with-handler ((tail: e-b () 'from-b))
                        (let ((r1 (with-exception-catcher
                                   (lambda (e) (error-exception? e))
                                   (lambda () (perform-cap cap 42) #f)))
                              (r2 (perform e-b)))
                          (set! b-res (list r1 r2))))))))
           (thread-start! tb)
           (thread-join! tb)))))
    (test-equal '(#t from-b) b-res))

  (let ((eff (make-effect 'cap-affine-eff))
        (saved-k #f)
        (leaked-cap #f))
    (with-handler ((eff (k v) (set! saved-k k) 'susp))
      (call-with-tail-capability
       (lambda (x) (fx* x 3))
       (lambda (cap)
         (set! leaked-cap cap)
         (let ((v (perform eff 0)))
           (perform-cap cap v)))))
    (test-equal #t
      (with-exception-catcher
       (lambda (e) (error-exception? e))
       (lambda () (perform-cap leaked-cap 7) #f)))
    (let ((tb (make-thread (lambda () (resume saved-k 14)))))
      (thread-start! tb)
      (test-equal 42 (thread-join! tb)))
    (test-equal #t
      (with-exception-catcher
       (lambda (e) (error-exception? e))
       (lambda () (perform-cap leaked-cap 7) #f))))

  ;; 13. Scope-matched zero-allocation tail-perform elision soundness:
  ;;     - Direct tail perform restores handlers cleanly across normal return,
  ;;       outer escaping exception (with inner dynamic-wind inside clause), and
  ;;       outer continuable exception.
  ;;     - Intervening exception catcher or intervening dynamic-wind (both bare
  ;;       and inside a prompt) disables elision so the catcher / after-thunk
  ;;       observes the full active handler stack.
  (let ((e-direct (make-effect 'elide-direct))
        (e-check (make-effect 'elide-check))
        (pt (make-continuation-prompt-tag 'elide-pt)))
    ;; 13a. Direct elided tail perform with continuable outer exception handler
    (test-equal '(outer-handled-elided 101)
      (with-exception-handler
       (lambda (exc)
         ;; Outer continuable handler MUST NOT see e-direct as active
         (if (with-exception-catcher (lambda (_) #t) (lambda () (perform e-direct 0) #f))
             100
             -999))
       (lambda ()
         (with-handler ((tail: e-direct (x)
                          (if (fx= x 0) (raise 'cont-sig) (fx+ x 1))))
           (let ((a (perform e-direct 0)))
             (list 'outer-handled-elided (perform e-direct a)))))))

    ;; 13b. Intervening catcher inside bare with-handler MUST see e-direct alive
    (test-equal '(caught-inside 42)
      (with-handler ((tail: e-direct (x)
                       (if (fx= x 0) (raise 'inner-boom) (fx+ x 2))))
        (with-exception-catcher
         (lambda (exc) (list 'caught-inside (perform e-direct 40)))
         (lambda () (perform e-direct 0)))))

    ;; 13c. Intervening dynamic-wind inside BOTH bare and prompted with-handler
    ;;      MUST observe e-direct alive inside its after-thunk!
    (let ((bare-after #f)
          (prompt-after #f))
      (test-equal 'dw-boom
        (with-exception-catcher
         (lambda (e) e)
         (lambda ()
           (with-handler ((tail: e-direct (x)
                            (if (fx= x 0) (raise 'dw-boom) (fx+ x 5))))
             (dynamic-wind
               (lambda () #!void)
               (lambda () (perform e-direct 0))
               (lambda () (set! bare-after (perform e-direct 10))))))))
      (test-equal 15 bare-after)

      (test-equal 'dw-prompt-boom
        (with-exception-catcher
         (lambda (e) e)
         (lambda ()
           (call-with-continuation-prompt
            (lambda ()
              (with-handler ((tail: e-direct (x)
                               (if (fx= x 0) (raise 'dw-prompt-boom) (fx+ x 7))))
                (dynamic-wind
                  (lambda () #!void)
                  (lambda () (perform e-direct 0))
                  (lambda () (set! prompt-after (perform e-direct 20))))))
            pt))))
      (test-equal 27 prompt-after))

    ;; 13d. Inner dynamic-wind inside elided tail clause unwinds under outer scope
    (let ((clause-after #f))
      (test-equal 'clause-boom
        (with-exception-catcher
         (lambda (e) e)
         (lambda ()
           (with-handler ((tail: e-check () 'outer-check))
             (with-handler ((tail: e-direct ()
                              (dynamic-wind
                                (lambda () #!void)
                                (lambda () (raise 'clause-boom))
                                (lambda () (set! clause-after (perform e-check))))))
               (perform e-direct))))))
      (test-equal 'outer-check clause-after)))

  ;; 14. Dynamic environment (parameterization) isolation across algebraic effect
  ;;     `resume`, `resume-multishot`, `resume-with-thunk`, and `resume-with-exception`
  (let ((p (make-parameter 1))
        (q (make-parameter 10))
        (ask (make-effect 'param-delim-ask))
        (k1 #f) (k2 #f) (k3 #f) (k4 #f) (k5 #f))
    (parameterize ((p 2))
      (with-handler ((ask (k) (set! k1 k) 'susp)) (perform ask) (p)))
    (parameterize ((p 2))
      (with-handler ((ask (k) (set! k2 k) 'susp)) (perform ask) (p)))
    (parameterize ((p 2))
      (with-handler ((ask (k) (set! k3 k) 'susp))
        (parameterize ((q 20))
          (perform ask)
          (list (p) (q)))))
    (parameterize ((p 2))
      (with-handler ((ask (k) (set! k4 k) 'susp))
        (let ((v (perform ask)))
          (list v (p)))))
    (let ((pt-ex (make-continuation-prompt-tag 'param-ex)))
      (parameterize ((p 2))
        (with-handler ((ask (k) (set! k5 k) 'susp))
          (call-with-continuation-prompt
           (lambda ()
             (with-exception-handler
              (lambda (e)
                (abort-current-continuation pt-ex (list 'caught e (p))))
              (lambda () (perform ask) 'ok)))
           pt-ex
           (lambda (v) v))))
      (test-equal 1 (resume k1 #f))
      (test-equal 3 (parameterize ((p 3)) (resume k2 #f)))
      (test-equal '((1 20) (3 20))
        (list (resume-multishot k3 #f)
              (parameterize ((p 3)) (resume-multishot k3 #f))))
      (test-equal '(42 5)
        (parameterize ((p 5))
          (resume-with-thunk k4 (lambda () 42))))
      (test-equal '(caught boom 6)
        (parameterize ((p 6))
          (resume-with-exception k5 'boom))))))

;;;----------------------------------------------------------------------------
;;; Direct scoped top-level tail handler & tail capability guard coherency

;; 1. Top-level tail handler with inner dynamic-wind escaping exception:
;;    after-thunk must observe the tail handler still active; outer catcher
;;    must observe it torn down.
(let ((eff (make-effect 'direct-tail-dw))
      (log '()))
  (let ((res
         (with-exception-catcher
          (lambda (e)
            (set! log (cons (list 'catcher e) log))
            (with-exception-catcher
             (lambda (_) 'unhandled-after-escape)
             (lambda () (perform eff 99))))
          (lambda ()
            (with-handler
             ((tail: eff (x) (+ x 10)))
             (dynamic-wind
               (lambda () (set! log (cons 'before log)))
               (lambda ()
                 (let ((v (perform eff 5)))
                   (set! log (cons (list 'body v) log))
                   (raise 'escape-now)))
               (lambda ()
                 (set! log (cons (list 'after (perform eff 7)) log)))))))))
    (test-equal 'unhandled-after-escape res)
    (test-equal '(before (body 15) (after 17) (catcher escape-now))
      (reverse log))))

;; 2. Top-level tail handler with outer continuable exception handler:
;;    outer handler must not see inner tail handler; after returning a value,
;;    the inner tail handler must be restored (including when raised inside
;;    the tail clause itself).
(let ((eff (make-effect 'direct-tail-cont))
      (outer-saw-unhandled #f))
  (let ((res
         (with-exception-handler
          (lambda (e)
            (set! outer-saw-unhandled
                  (with-exception-catcher
                   (lambda (_) #t)
                   (lambda () (perform eff 0) #f)))
            (+ e 100))
          (lambda ()
            (with-handler
             ((tail: eff (x)
                (if (= x 1) (raise 20) (+ x 1))))
             (let* ((a (perform eff 1))
                    (b (perform eff 2)))
               (list a b)))))))
    (test-equal #t outer-saw-unhandled)
    (test-equal '(120 3) res)))

;; 3. Top-level tail capability with inner dynamic-wind escaping exception:
;;    after-thunk must observe the capability still live; outer catcher must
;;    observe it invalidated.
(let ((log '())
      (leaked-cap #f))
  (let ((res
         (with-exception-catcher
          (lambda (e)
            (set! log (cons (list 'catcher e) log))
            (with-exception-catcher
             (lambda (_) 'cap-invalid-after-escape)
             (lambda () (perform-cap leaked-cap 99))))
          (lambda ()
            (call-with-tail-capability
             (lambda (x) (* x 3))
             (lambda (cap)
               (set! leaked-cap cap)
               (dynamic-wind
                 (lambda () (set! log (cons 'before log)))
                 (lambda ()
                   (let ((v (perform-cap cap 4)))
                     (set! log (cons (list 'body v) log))
                     (raise 'cap-boom)))
                 (lambda ()
                   (set! log (cons (list 'after (perform-cap cap 5)) log))))))))))
    (test-equal 'cap-invalid-after-escape res)
    (test-equal '(before (body 12) (after 15) (catcher cap-boom))
      (reverse log))))

;; 4. Top-level tail capability with outer continuable exception handler:
;;    outer handler sees capability inactive; after continuable return,
;;    capability is restored to live; after normal exit, capability is dead.
(let ((outer-saw-dead #f)
      (leaked-cap #f))
  (let ((res
         (with-exception-handler
          (lambda (e)
            (set! outer-saw-dead
                  (with-exception-catcher
                   (lambda (_) #t)
                   (lambda () (perform-cap leaked-cap 0) #f)))
            (+ e 50))
          (lambda ()
            (call-with-tail-capability
             (lambda (x) (* x 2))
             (lambda (cap)
               (set! leaked-cap cap)
               (let* ((a (raise 7))
                      (b (perform-cap cap a)))
                 (list a b))))))))
    (test-equal #t outer-saw-dead)
    (test-equal '(57 114) res)
    (test-equal 'dead-after-exit
      (with-exception-catcher
       (lambda (_) 'dead-after-exit)
       (lambda () (perform-cap leaked-cap 1))))))

;; 5. Top-level tail handler with return: clause and multiple values.
(let ((eff (make-effect 'direct-tail-mv)))
  (test-equal 30
    (with-handler
     ((tail: eff (x) (+ x 5))
      (return: (a b) (+ a b)))
     (values (perform eff 10) (perform eff 10)))))

;; 6. Multi-shot resume with empty prefix and generator multi-shot freeze/COW.
(let ((eff (make-effect 'mshot-empty-prefix)))
  (test-equal '(11 21 31)
    (with-handler
     ((eff (k x)
        (list (resume-multishot k (+ x 10))
              (resume-multishot k (+ x 20))
              (resume-multishot k (+ x 30)))))
     (+ 1 (perform eff 0)))))

;;;============================================================================

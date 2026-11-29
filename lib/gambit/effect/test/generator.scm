;;;============================================================================

;;; File: "generator.scm"

;;; (gambit effect) -- Generator Non-Local Escapes, Multi-Value Return/Yield & Winding Fault Safety

;;;============================================================================
;;; Generator Lifecycle Coherency Across Non-Local Control Escapes

;; Escaping a running generator via abort-current-continuation, raw/prompted
;; call/1cc, or an outer suspending effect must transition the generator
;; cleanly to DONE (#!eof on subsequent calls) rather than leaving it stuck in
;; RUNNING, while resuming an outer suspending effect restores RUNNING cleanly.
(let ((tag (make-continuation-prompt-tag 'gen-esc-tag))
      (outer-eff (make-effect 'gen-outer-eff)))
  ;; 1. abort-current-continuation escape -> clean #!eof + detached mc-cell/h-cell
  (let* ((g1 (make-generator
              (lambda ()
                (perform yield 'y1)
                (abort-current-continuation tag 'aborted-out))))
         (gen1 (##closure-ref g1 1)))
    (test-equal 'y1 (g1))
    (test-equal 'aborted-out
      (call-with-continuation-prompt (lambda () (g1)) tag (lambda (v) v)))
    (test-equal #!eof (g1))
    (test-equal '() (cdr (##structure-ref gen1 5 (##structure-type gen1) #f)))
    (test-equal '() (cdr (##structure-ref gen1 6 (##structure-type gen1) #f))))

  ;; 2. abort-current-continuation across throwing dynamic-wind after-thunk:
  ;;    rollback keeps generator alive and yielding subsequent values!
  (let ((g-rb (make-generator
               (lambda ()
                 (perform yield 'before-rb)
                 (with-exception-catcher
                  (lambda (e) 'rolled-back)
                  (lambda ()
                    (dynamic-wind
                      (lambda () #!void)
                      (lambda () (abort-current-continuation tag 'never))
                      (lambda () (error "gen-after-boom")))))
                 (perform yield 'after-rb)))))
    (test-equal 'before-rb (g-rb))
    (test-equal 'after-rb
      (call-with-continuation-prompt (lambda () (g-rb)) tag (lambda (v) 'wrong)))
    (test-equal #!eof (g-rb)))

  ;; 3. Raw call/1cc escape -> clean #!eof
  (let ((g-raw #f))
    (test-equal 'raw-escaped
      (call/1cc
       (lambda (k)
         (set! g-raw (make-generator
                      (lambda ()
                        (perform yield 'a)
                        (k 'raw-escaped))))
         (test-equal 'a (g-raw))
         (g-raw))))
    (test-equal #!eof (g-raw)))

  ;; 4. Prompted non-composable call/1cc escape -> clean #!eof
  (let ((g-nc #f))
    (test-equal 'nc-escaped
      (call-with-continuation-prompt
       (lambda ()
         (call/1cc
          (lambda (k)
            (set! g-nc (make-generator
                        (lambda ()
                          (perform yield 'b)
                          (k 'nc-escaped))))
            (test-equal 'b (g-nc))
            (g-nc))
          tag))
       tag))
    (test-equal #!eof (g-nc)))

  ;; 5. Outer suspending effect: abandoned (non-resuming) -> clean #!eof
  (let ((g-ab (make-generator
               (lambda ()
                 (perform yield 'first)
                 (perform outer-eff 'bye)))))
    (test-equal 'first (g-ab))
    (test-equal '(handled bye)
      (with-handler ((outer-eff (k v) (list 'handled v)))
        (g-ab)))
    (test-equal #!eof (g-ab)))

  ;; 6. Outer suspending effect: resumed -> restores RUNNING, yields next item, finishes to #!eof
  (let ((g-res (make-generator
                (lambda ()
                  (perform yield 'start)
                  (let ((x (perform outer-eff 10)))
                    (perform yield (+ x 5)))))))
    (test-equal 'start (g-res))
    (test-equal 25
      (with-handler ((outer-eff (k v)
                       ;; While suspended at outer-eff, calling (g-res) returns #!eof (not stuck!)
                       (test-equal #!eof (g-res))
                       (resume k (* v 2))))
        (g-res)))
    (test-equal #!eof (g-res))))

;; Adaptive-P SMP torture: concurrent generator non-local escapes (abort,
;; raw call/1cc, outer effect abandon & resume) interleaved with GC.
(let* ((num-threads (max 2 (min 12 (##current-vm-processor-count))))
       (rounds 30)
       (ok-count (make-atomic-fxbox 0)))
  (let ((threads
         (let loop ((t 0) (acc '()))
           (if (fx= t num-threads)
               acc
               (loop (fx+ t 1)
                     (cons
                      (thread-start!
                       (make-thread
                        (lambda ()
                          (let ((tg (make-continuation-prompt-tag 'smp-ge))
                                (eo (make-effect 'smp-ge-eff)))
                            (let rloop ((r 0) (good #t))
                              (if (fx< r rounds)
                                  (let* ((g1 (make-generator
                                              (lambda ()
                                                (perform yield r)
                                                (abort-current-continuation tg 'esc))))
                                         (v1a (g1))
                                         (v1b (call-with-continuation-prompt
                                               (lambda () (g1)) tg (lambda (v) v)))
                                         (v1c (g1))
                                         (g2 (make-generator
                                              (lambda ()
                                                (perform yield r)
                                                (perform yield (fx+ (perform eo r) 1)))))
                                         (v2a (g2))
                                         (v2b (with-handler ((eo (k v) (resume k (fx+ v 10))))
                                                (g2)))
                                         (v2c (g2)))
                                    (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                    (rloop (fx+ r 1)
                                           (and good
                                                (fx= v1a r) (eq? v1b 'esc) (eof-object? v1c)
                                                (fx= v2a r) (fx= v2b (fx+ r 11)) (eof-object? v2c))))
                                  (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                      acc))))))
    (for-each thread-join! threads)
    (test-equal num-threads (atomic-fxbox-ref ok-count))))

;; Out-of-scope tail-position return: clause execution & full 0/1/N multiple-value
;; return: dispatch for both suspending and tail-resumptive handlers.
(let ((e-ret (make-effect 'ret-scope))
      (e-ch  (make-effect 'ret-choose)))
  ;; Performing the same effect inside a suspending handler's return: clause
  ;; must dispatch to the enclosing outer handler (never hijacked by inner),
  ;; matching tail-resumptive handler semantics identically.
  (test-equal '(outer 40)
    (with-handler
      ((e-ret (k x) (list 'outer x)))
      (with-handler
        ((e-ret (k x) (resume k (fx+ x 1)))
         (return: (v) (perform e-ret (fx* v 10))))
        (perform e-ret 3))))
  (test-equal '(outer 40)
    (with-handler
      ((e-ret (k x) (list 'outer x)))
      (with-handler
        ((tail: e-ret (x) (fx+ x 1))
         (return: (v) (perform e-ret (fx* v 10))))
        (perform e-ret 3))))
  ;; Multi-shot resume-multishot runs return: once per branch outside inner handler
  (test-equal '(10 20)
    (with-handler
      ((e-ret (k x) (resume k (fx* x 10))))
      (with-handler
        ((e-ch (k) (append (resume-multishot k 1) (resume-multishot k 2)))
         (e-ret (k x) (resume k (fx+ x 999)))
         (return: (x) (list (perform e-ret x))))
        (perform e-ch))))
  ;; 0-value, 2-value, and 3-value return: clauses (both suspending and tail)
  (test-equal 'susp-zero
    (with-handler
      ((e-ret (k x) (resume k x))
       (return: () 'susp-zero))
      (perform e-ret 1)
      (values)))
  (test-equal 'tail-zero
    (with-handler
      ((tail: e-ret (x) x)
       (return: () 'tail-zero))
      (perform e-ret 1)
      (values)))
  (test-equal '(susp-2 11 22)
    (with-handler
      ((e-ret (k x) (resume k (fx+ x 1)))
       (return: (a b) (list 'susp-2 a b)))
      (values (perform e-ret 10) (perform e-ret 21))))
  (test-equal '(tail-2 11 22)
    (with-handler
      ((tail: e-ret (x) (fx+ x 1))
       (return: (a b) (list 'tail-2 a b)))
      (values (perform e-ret 10) (perform e-ret 21))))
  (test-equal 60
    (with-handler
      ((e-ret (k x) (resume k x))
       (return: (a b c) (fx+ a b c)))
      (values (perform e-ret 10) (perform e-ret 20) (perform e-ret 30))))
  ;; Exception raised inside return: observes clean outer stack (inner popped)
  (test-equal '(caught-ret-exc outer-alive)
    (with-handler
      ((tail: e-ret (x) 'outer-alive))
      (with-exception-catcher
       (lambda (ex) (list ex (perform e-ret 0)))
       (lambda ()
         (with-handler
           ((e-ret (k x) (resume k 'inner-zombie))
            (return: (v) (raise 'caught-ret-exc)))
           (perform e-ret 1))))))
  (test-equal '(caught-tail-ret-exc outer-alive)
    (with-handler
      ((tail: e-ret (x) 'outer-alive))
      (with-exception-catcher
       (lambda (ex) (list ex (perform e-ret 0)))
       (lambda ()
         (with-handler
           ((tail: e-ret (x) 'inner-zombie)
            (return: (v) (raise 'caught-tail-ret-exc)))
           (perform e-ret 1))))))
  ;; Adaptive-P SMP torture combining out-of-scope return: + multival + ##gc
  (let* ((hw (##current-vm-processor-count))
         (num-threads (max 2 (min 8 hw)))
         (rounds 30)
         (ok-count (make-atomic-fxbox 0)))
    (let ((threads
           (let loop ((t 0) (acc '()))
             (if (fx= t num-threads)
                 acc
                 (loop (fx+ t 1)
                       (cons
                        (thread-start!
                         (make-thread
                          (lambda ()
                            (let ((e1 (make-effect 'smp-ret1))
                                  (e2 (make-effect 'smp-ret2)))
                              (let rloop ((r 0) (good #t))
                                (if (fx< r rounds)
                                    (let ((r1
                                           (with-handler
                                             ((e1 (k x) (fx+ x 100)))
                                             (with-handler
                                               ((e1 (k x) (resume k (fx+ x 1)))
                                                (return: (a b) (perform e1 (fx+ a b))))
                                               (values (perform e1 r) (perform e1 1)))))
                                          (r2
                                           (with-handler
                                             ((tail: e2 (x) (fx* x 2)))
                                             (with-handler
                                               ((tail: e2 (x) (fx+ x 1))
                                                (return: (a b) (perform e2 (fx+ a b))))
                                               (values (perform e2 r) (perform e2 1))))))
                                      (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                      (rloop (fx+ r 1)
                                             (and good
                                                  (fx= r1 (fx+ r 103))
                                                  (fx= r2 (fx* (fx+ r 3) 2)))))
                                    (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                        acc))))))
      (for-each thread-join! threads)
      (test-equal num-threads (atomic-fxbox-ref ok-count)))))

;;;============================================================================
;;; Generator Slow-Path Unwind-Hook Coherency, Multi-Value Yield, and
;;; Winding-Transition Fault Safety

(let ()
  ;; Slow-path yield (inside continuation mark) followed by exception transitions
  ;; the generator cleanly to DONE (#!eof) rather than wedging in RUNNING.
  (let ((g (make-generator
            (lambda ()
              (with-continuation-mark 'gen-mk 'v1
                (perform yield 10))
              (raise 'slow-gen-boom)))))
    (test-equal 10 (g))
    (test-equal 'slow-gen-boom
      (with-exception-catcher (lambda (e) e) (lambda () (g))))
    (test-equal #!eof (g))
    (test-equal #!eof (g)))

  ;; Slow-path yield followed by outer prompt abort transitions to DONE (#!eof).
  (let* ((pt (make-continuation-prompt-tag 'slow-gen-abort))
         (g (make-generator
             (lambda ()
               (with-continuation-mark 'gen-mk 'v1
                 (perform yield 11))
               (abort-current-continuation pt 'aborted-out)))))
    (test-equal 11 (g))
    (test-equal 'aborted-out
      (call-with-continuation-prompt (lambda () (g)) pt (lambda (x) x)))
    (test-equal #!eof (g)))

  ;; Slow-path yield followed by subsequent yield outside mark, then exception.
  (let ((g (make-generator
            (lambda ()
              (with-continuation-mark 'gen-mk 'v1
                (perform yield 21))
              (perform yield 22)
              (raise 'second-stage-boom)))))
    (test-equal 21 (g))
    (test-equal 22 (g))
    (test-equal 'second-stage-boom
      (with-exception-catcher (lambda (e) e) (lambda () (g))))
    (test-equal #!eof (g)))

  ;; Slow-path yield inside inner suspending handler, then outer effect abort.
  (let ((e-inner (make-effect 'slow-gen-inner))
        (e-outer (make-effect 'slow-gen-outer)))
    (let ((g (make-generator
              (lambda ()
                (with-handler ((e-inner (k v) (resume k (fx* v 10))))
                  (perform yield (perform e-inner 3))
                  (perform e-outer 99)
                  (perform yield 40))))))
      (test-equal 30 (g))
      (test-equal '(intercepted 99)
        (with-handler ((e-outer (k v) (list 'intercepted v)))
          (g)))
      (test-equal #!eof (g))))

  ;; Nested generators where inner yields via slow path then raises.
  (let* ((inner (make-generator
                 (lambda ()
                   (with-continuation-mark 'k 1 (perform yield 10))
                   (raise 'inner-slow-boom))))
         (outer (make-generator
                 (lambda ()
                   (perform yield (inner))
                   (perform yield (inner))))))
    (test-equal 10 (outer))
    (test-equal 'inner-slow-boom
      (with-exception-catcher (lambda (e) e) (lambda () (outer))))
    (test-equal #!eof (outer))
    (test-equal #!eof (inner)))

  ;; Multi-value and 0-value yields (0 / 1 / 2 / 3 values) stay live and finish cleanly.
  (let ((g (make-generator
            (lambda ()
              (perform yield)
              (perform yield 'single)
              (perform yield 'a 'b)
              (perform yield 10 20 30)))))
    (test-equal '() (call-with-values g list))
    (test-equal '(single) (call-with-values g list))
    (test-equal '(a b) (call-with-values g list))
    (test-equal '(10 20 30) (call-with-values g list))
    (test-equal #!eof (g)))

  ;; Generator dynamic-wind before-thunk raising on re-entry (both fast & slow paths)
  ;; is delivered to the caller's exception catcher and transitions generator to DONE.
  (let* ((n 0)
         (g (make-generator
             (lambda ()
               (dynamic-wind
                 (lambda ()
                   (set! n (fx+ n 1))
                   (if (fx= n 2) (raise 'fast-before-boom)))
                 (lambda ()
                   (perform yield 1)
                   (perform yield 2))
                 (lambda () #!void))))))
    (test-equal 1 (g))
    (test-equal 'fast-before-boom
      (with-exception-catcher (lambda (e) e) (lambda () (g))))
    (test-equal #!eof (g)))

  (let* ((n 0)
         (g (make-generator
             (lambda ()
               (dynamic-wind
                 (lambda ()
                   (set! n (fx+ n 1))
                   (if (fx= n 2) (raise 'slow-before-boom)))
                 (lambda ()
                   (with-continuation-mark 'k 1 (perform yield 1))
                   (perform yield 2))
                 (lambda () #!void))))))
    (test-equal 1 (g))
    (test-equal 'slow-before-boom
      (with-exception-catcher (lambda (e) e) (lambda () (g))))
    (test-equal #!eof (g)))

  ;; Trampolined caller dynamic-wind after-thunk raising during generator resume
  ;; leaves caller marks unpolluted and transitions generator cleanly to DONE.
  (let* ((pt (make-continuation-prompt-tag 'gen-tramp-after))
         (saw-marks #f)
         (g (make-generator
             (lambda ()
               (with-continuation-mark 'gen-only 'leak
                 (perform yield 1))
               (perform yield 2)))))
    (test-equal 1 (g))
    (test-equal 'tramp-after-boom
      (with-exception-catcher
       (lambda (e) e)
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (dynamic-wind
              (lambda () #!void)
              (lambda () (g))
              (lambda ()
                (set! saw-marks
                      (continuation-mark-set->list (current-continuation-marks) 'gen-only))
                (raise 'tramp-after-boom))))
          pt))))
    (test-equal '() saw-marks)
    (test-equal #!eof (g)))

  ;; Untramped bare caller dynamic-wind after-thunk raising inside an enclosing
  ;; prompt must NEVER leak a stale unwind-guard frame onto the metacontinuation.
  (let* ((pt (make-continuation-prompt-tag 'gen-untramp-after))
         (saw-marks #f)
         (g (make-generator
             (lambda ()
               (with-continuation-mark 'gen-only 'leak
                 (perform yield 1))
               (perform yield 2)))))
    (test-equal 1 (g))
    (test-equal 'untramp-after-boom
      (call-with-continuation-prompt
       (lambda ()
         (with-exception-catcher
          (lambda (e) e)
          (lambda ()
            (dynamic-wind
              (lambda () #!void)
              (lambda () (g))
              (lambda ()
                (set! saw-marks
                      (continuation-mark-set->list (current-continuation-marks) 'gen-only))
                (raise 'untramp-after-boom))))))
       pt))
    (test-equal '() saw-marks))

  ;; Cross-thread generator migration after slow-path yield and fault.
  (let ((g (make-generator
            (lambda ()
              (with-continuation-mark 'mk 'x (perform yield 101))
              (raise 'migrated-boom)))))
    (test-equal 101 (g))
    (let ((th (thread-start!
               (make-thread
                (lambda ()
                  (let ((c (with-exception-catcher (lambda (e) e) (lambda () (g)))))
                    (list c (g))))))))
      (test-equal (list 'migrated-boom #!eof) (thread-join! th))))

  ;; Adaptive-P SMP torture combining slow-path yields, 0/2/3-value yields,
  ;; outer aborts, and winding before-thunk faults with concurrent ##gc.
  (let* ((hw (##current-vm-processor-count))
         (num-threads (max 2 (min 8 hw)))
         (rounds 30)
         (ok-count (make-atomic-fxbox 0)))
    (let ((threads
           (let loop ((t 0) (acc '()))
             (if (fx= t num-threads)
                 acc
                 (loop (fx+ t 1)
                       (cons
                        (thread-start!
                         (make-thread
                          (lambda ()
                            (let ((pt (make-continuation-prompt-tag 'smp-gen-pt)))
                              (let rloop ((r 0) (good #t))
                                (if (fx< r rounds)
                                    (let* ((g1 (make-generator
                                                (lambda ()
                                                  (with-continuation-mark 'mk r
                                                    (perform yield r (fx+ r 1)))
                                                  (raise 'smp-slow-err))))
                                           (v1 (call-with-values g1 list))
                                           (e1 (with-exception-catcher (lambda (e) e) (lambda () (g1))))
                                           (d1 (g1))
                                           (g2 (make-generator
                                                (lambda ()
                                                  (with-continuation-mark 'mk r
                                                    (perform yield))
                                                  (abort-current-continuation pt 'smp-ab))))
                                           (v2 (call-with-values g2 list))
                                           (a2 (call-with-continuation-prompt
                                                (lambda () (g2)) pt (lambda (x) x)))
                                           (d2 (g2))
                                           (cnt 0)
                                           (g3 (make-generator
                                                (lambda ()
                                                  (dynamic-wind
                                                    (lambda ()
                                                      (set! cnt (fx+ cnt 1))
                                                      (if (fx= cnt 2) (raise 'smp-dw-err)))
                                                    (lambda () (perform yield r) (perform yield 0))
                                                    (lambda () #!void)))))
                                           (v3 (g3))
                                           (e3 (with-exception-catcher (lambda (e) e) (lambda () (g3))))
                                           (d3 (g3)))
                                      (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                      (rloop (fx+ r 1)
                                             (and good
                                                  (equal? v1 (list r (fx+ r 1)))
                                                  (eq? e1 'smp-slow-err)
                                                  (eof-object? d1)
                                                  (null? v2)
                                                  (eq? a2 'smp-ab)
                                                  (eof-object? d2)
                                                  (fx= v3 r)
                                                  (eq? e3 'smp-dw-err)
                                                  (eof-object? d3))))
                                    (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                        acc))))))
      (for-each thread-join! threads)
      (test-equal num-threads (atomic-fxbox-ref ok-count)))))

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
    (test-equal num-threads (atomic-fxbox-ref ok-count))))

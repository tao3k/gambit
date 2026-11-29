;;;============================================================================
;;; Zero-Capture Continuable Fork-Join Combinators & Stale Guard Elimination

(let* ((w (max 2 (min 4 (##current-vm-processor-count))))
       (pool (make-work-stealing-pool w)))
  (parameterize ((current-work-stealing-pool pool))
    ;; 1. Continuable exceptions in parallel-vector-map, parallel-reduce, and
    ;;    parallel-for-each preserve exact return values (bare AND inside prompt).
    (test-equal '#(143 1 2 3 4 5 6 7)
      (with-exception-handler
       (lambda (e) (+ e 100))
       (lambda ()
         (parallel-vector-map
          (lambda (x) (if (= x 0) (+ 1 (raise 42)) x))
          (vector 0 1 2 3 4 5 6 7)
          1))))

    (test-equal '#(143 1 2 3 4 5 6 7)
      (with-exception-handler
       (lambda (e) (+ e 100))
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (parallel-vector-map
             (lambda (x) (if (= x 0) (+ 1 (raise 42)) x))
             (vector 0 1 2 3 4 5 6 7)
             1))))))

    (test-equal 171
      (with-exception-handler
       (lambda (e) (+ e 100))
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (parallel-reduce
             (lambda (a b) (if (= b 0) (+ a 1 (raise 42)) (+ a b)))
             0
             (vector 0 1 2 3 4 5 6 7)
             1))))))

    (let ((acc (make-atomic-fxbox 0)))
      (with-exception-handler
       (lambda (e) (+ e 100))
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (parallel-for-each
             (lambda (x)
               (let ((v (if (= x 0) (+ 1 (raise 42)) x)))
                 (atomic-fxbox-fetch-add! acc v)))
             '(0 1 2 3 4 5 6 7)
             1)))))
      (test-equal 171 (atomic-fxbox-ref acc)))

    ;; 2. Escaping with-exception-catcher INSIDE a SRFI-226 prompt joins all right
    ;;    futures BEFORE catcher body runs and leaves zero stale unwind-guards.
    (let ((rd (make-atomic-fxbox 0))
          (catcher-saw -1))
      (test-equal 'fj-esc
        (call-with-continuation-prompt
         (lambda ()
           (with-exception-catcher
            (lambda (e)
              (set! catcher-saw (atomic-fxbox-ref rd 'acquire))
              e)
            (lambda ()
              (parallel-vector-map
               (lambda (x)
                 (cond
                   ((= x 0) (raise 'fj-esc))
                   ((= x 7)
                    (let spin ((k 0)) (if (< k 30) (begin (thread-yield!) (spin (+ k 1)))))
                    (atomic-fxbox-set! rd 1 'release)
                    x)
                   (else x)))
               (vector 0 1 2 3 4 5 6 7)
               1))))))
      (test-equal 1 (atomic-fxbox-ref rd 'acquire))
      (test-equal 1 catcher-saw))

    ;; 3. Concurrent multi-thread torture: continuable + escaping exceptions inside
    ;;    prompts across w threads with ##gc.
    (let* ((ok (make-atomic-fxbox 0))
           (threads
            (let loop ((t 0) (acc '()))
              (if (= t w)
                  acc
                  (loop (+ t 1)
                        (cons
                         (thread-start!
                          (make-thread
                           (lambda ()
                             (parameterize ((current-work-stealing-pool pool))
                               (let ((vec (vector 0 1 2 3 4 5 6 7)))
                                 (let rloop ((r 0) (good #t))
                                   (if (< r 12)
                                       (let* ((v1 (with-exception-handler
                                                   (lambda (e) (+ e 10))
                                                   (lambda ()
                                                     (call-with-continuation-prompt
                                                      (lambda ()
                                                        (parallel-vector-map
                                                         (lambda (x) (if (= x 0) (+ 1 (raise r)) x))
                                                         vec 1))))))
                                              (v2 (call-with-continuation-prompt
                                                   (lambda ()
                                                     (with-exception-catcher
                                                      (lambda (e) e)
                                                      (lambda ()
                                                        (parallel-vector-map
                                                         (lambda (x) (if (= x 0) (raise r) x))
                                                         vec 1)))))))
                                         (if (and (= t 0) (= (bitwise-and r 3) 3)) (##gc))
                                         (rloop (+ r 1)
                                                (and good
                                                     (= (vector-ref v1 0) (+ r 11))
                                                     (= v2 r))))
                                       (if good (atomic-fxbox-fetch-add! ok 1)))))))))
                         acc))))))
      (for-each thread-join! threads)
      (test-equal w (atomic-fxbox-ref ok))))
  (work-stealing-pool-shutdown! pool))

;;;============================================================================
;;; Future Single-Execution Re-Entry Guard & Non-Local-Escape Isolation + Pool Dekker Stress

(let ()
  ;; Deterministic inline-force helper using a shut-down 1-worker pool
  (let ((pool (make-work-stealing-pool 1)))
    (work-stealing-pool-shutdown! pool)

    ;; 1. Outer suspending effect resume-multishot second replay into completed future
    ;;    is rejected by the before-thunk re-entry guard (strict single execution!).
    (let* ((e (make-effect 'fut-iso-ms-e))
           (runs 0)
           (saved-k #f)
           (f (make-future
               (lambda ()
                 (let ((v (perform e 10)))
                   (set! runs (+ runs 1))
                   (+ v 1)))
               pool)))
      (test-equal 21
        (with-handler ((e (k v)
                         (set! saved-k k)
                         (resume-multishot k (+ v 10))))
          (future-force f)))
      (test-equal 1 runs)
      (test-equal #t (future-ready? f))
      (test-equal #t (raises-error? (lambda () (resume-multishot saved-k 99))))
      (test-equal 1 runs)
      (test-equal 21 (future-force f)))

    ;; 2. Composable continuation captured inside inline future-force: first completion
    ;;    succeeds once, second replay is rejected by the re-entry guard (runs == 1!).
    (let* ((pt (make-continuation-prompt-tag 'fut-iso-comp))
           (runs 0)
           (saved-k #f)
           (f (make-future
               (lambda ()
                 (let ((v (call-with-composable-continuation
                           (lambda (k) (set! saved-k k) 10)
                           pt)))
                   (set! runs (+ runs 1))
                   v))
               pool)))
      (test-equal 10 (call-with-continuation-prompt (lambda () (future-force f)) pt))
      (test-equal 1 runs)
      (test-equal #t (future-ready? f))
      (test-equal #t (raises-error? (lambda () (saved-k 20))))
      (test-equal 1 runs)
      (test-equal 10 (future-force f)))

    ;; 3. Raw call/cc escaping out of inline future-force (even with NO SRFI-226 prompt):
    ;;    dynamic-wind after-thunk marks future aborted/ready so subsequent forcing
    ;;    never livelocks or reports spurious reentrant cycle!
    (let ((f #f))
      (let ((esc-val
             (call-with-current-continuation
              (lambda (esc)
                (set! f (make-future (lambda () (esc 'raw-escaped)) pool))
                (future-force f)))))
        (test-equal 'raw-escaped esc-val)
        (test-equal #t (future-ready? f))
        (test-equal #t (raises-error? (lambda () (future-force f))))))

    ;; 4. Raw call/cc captured inside future and re-invoked after normal completion
    ;;    is rejected by the before-thunk re-entry guard (strict single execution!).
    (let* ((runs 0)
           (saved-raw #f)
           (reentry-err? #f)
           (f (make-future
               (lambda ()
                 (let ((v (call-with-current-continuation
                           (lambda (k) (set! saved-raw k) 42))))
                   (set! runs (+ runs 1))
                   v))
               pool)))
      (let ((r (with-exception-catcher
                (lambda (_) (set! reentry-err? #t) 'reentry-rejected)
                (lambda () (future-force f)))))
        (if (not reentry-err?)
            (begin
              (test-equal 42 r)
              (test-equal 1 runs)
              (saved-raw 99))))
      (test-equal #t reentry-err?)
      (test-equal 1 runs)
      (test-equal 42 (future-force f)))

    ;; 5. Inner prompt and inner suspending effect completely INSIDE a future thunk
    ;;    complete cleanly.
    (let* ((e-in (make-effect 'fut-iso-inner-e))
           (f (make-future
               (lambda ()
                 (with-handler ((e-in (k v) (resume k (* v 3))))
                   (+ 1 (perform e-in 10))))
               pool)))
      (test-equal 31 (future-force f))
      (test-equal #t (future-ready? f)))

    ;; 6. A raising dynamic-wind after-thunk during an inner perform MUST NOT
    ;;    poison rewind-escape state or wedge a subsequent or enclosing future's
    ;;    raw call/cc escape!
    (let ((e-af (make-effect 'fut-iso-after-e)))
      (with-handler ((e-af (k) (resume k 'ok)))
        (with-exception-catcher
         (lambda (_) #!void)
         (lambda ()
           (dynamic-wind
             (lambda () #!void)
             (lambda () (perform e-af))
             (lambda () (raise 'perform-after-boom))))))
      (test-equal #f (srfi/226#%tc-rewind-escape (srfi/226#%tc-current)))
      (let ((f-post #f))
        (call-with-current-continuation
         (lambda (esc)
           (set! f-post (make-future (lambda () (esc 'escaped-post)) pool))
           (future-force f-post)))
        (test-equal #t (future-ready? f-post)))
      ;; Enclosing future outside with-handler: even before with-handler returns,
      ;; level-bounded rewind-escape check aborts the enclosing future cleanly!
      (let ((f-out #f))
        (call-with-current-continuation
         (lambda (esc)
           (set! f-out
             (make-future
              (lambda ()
                (with-handler ((e-af (k) (resume k 'ok)))
                  (with-exception-catcher
                   (lambda (_) (esc 'escaped-from-catcher))
                   (lambda ()
                     (dynamic-wind
                       (lambda () #!void)
                       (lambda () (perform e-af))
                       (lambda () (raise 'inner-after-boom)))))))
              pool))
           (future-force f-out)))
        (test-equal #t (future-ready? f-out))
        (test-equal #t (raises-error? (lambda () (future-force f-out)))))))

  ;; 6. Adaptive-P bursty pool Dekker sleep/wake torture: repeatedly lets workers
  ;;    enter Dekker sleep and submits micro-batches across adaptive P cores.
  (let* ((p (##current-vm-processor-count))
         (w (max 2 (min 8 p)))
         (pool (make-work-stealing-pool w))
         (total 0))
    (parameterize ((current-work-stealing-pool pool))
      (let burst ((b 0))
        (if (< b 30)
            (let ((futs
                   (let mk ((i 0) (acc '()))
                     (if (= i w)
                         acc
                         (mk (+ i 1)
                             (cons (make-future (lambda () (+ b i)) pool) acc))))))
              (for-each (lambda (f) (set! total (+ total (future-force f)))) futs)
              (thread-yield!)
              (burst (+ b 1))))))
    (work-stealing-pool-shutdown! pool)
    (let ((expected (* 30 (quotient (* w (- w 1)) 2))))
      (test-equal (+ expected (* w (quotient (* 30 29) 2))) total)))

  ;; 7. Bare parallel-vector-map escaped by an unprompted call/1cc (empty prompt
  ;;    stack) MUST join spawned right-half futures before the escape returns.
  (let ((pool (make-work-stealing-pool 2))
        (right-done (make-atomic-fxbox 0))
        (saved #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (parameterize ((current-work-stealing-pool pool))
      (let ((r (call/1cc (lambda (k) (set! saved k) 'cap))))
        (if (eq? r 'cap)
            (parallel-vector-map
             (lambda (x)
               (if (fx= x 0)
                   (saved 'escaped-map)
                   (begin
                     (let loop ((i 0)) (if (fx< i 20000) (loop (fx+ i 1))))
                     (atomic-fxbox+/fetch! right-done 1)
                     x)))
             (let ((v (make-vector 200 1)))
               (vector-set! v 0 0)
               v)
             50)
            (begin
              (test-equal 'escaped-map r)
              (test-equal #t (fx> (atomic-fxbox-ref right-done) 0))
              (test-equal 150 (atomic-fxbox-ref right-done))
              (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))))
    (work-stealing-pool-shutdown! pool))

  ;; 8. Parallel algebraic effect handlers & continuation-mark propagation across
  ;;    work-stealing workers: enclosing tail: handlers and marks propagate into
  ;;    parallel-vector-map, parallel-for-each, and parallel-reduce; worker-local
  ;;    suspending handlers run independently; parent suspending prompts cannot be
  ;;    crossed by stolen workers; pooled workers restore clean state afterwards.
  (let* ((pool (make-work-stealing-pool (max 2 (min 4 (##current-vm-processor-count)))))
         (e-cfg (make-effect 'par-tail-cfg))
         (e-local (make-effect 'par-local-susp))
         (e-parent-susp (make-effect 'par-parent-susp))
         (fe-sum (make-atomic-fxbox 0)))
    (parameterize ((current-work-stealing-pool pool))
      (with-handler ((tail: e-cfg (x) (fx+ x 10)))
        (with-continuation-mark 'par-trace 'req-99
          (begin
            (let ((mapped
                   (parallel-vector-map
                    (lambda (x)
                      (let ((mk (continuation-mark-set-first (current-continuation-marks) 'par-trace #f)))
                        (with-handler ((e-local (k v) (resume k (fx+ v 1))))
                          (fx+ (perform e-cfg (perform e-local x))
                               (if (eq? mk 'req-99) 100 0)))))
                    (make-vector 120 1)
                    15)))
              (test-equal 120 (vector-length mapped))
              (test-equal 112 (vector-ref mapped 0))
              (test-equal 112 (vector-ref mapped 119)))
            (parallel-for-each
             (lambda (x)
               (atomic-fxbox+/fetch! fe-sum (perform e-cfg x)))
             (let loop ((i 0) (acc '())) (if (fx< i 80) (loop (fx+ i 1) (cons 1 acc)) acc))
             10)
            (test-equal 880 (atomic-fxbox-ref fe-sum))
            (test-equal 1100
              (parallel-reduce
               (lambda (a b) (fx+ a (if (fx= b 1) (perform e-cfg 1) b)))
               0
               (make-vector 100 1)
               15)))))
      ;; Parent suspending perform attempted inside a distinct worker thread MUST fail
      ;; cleanly without corrupting parent or worker pool state.
      (test-equal #t
        (with-handler ((e-parent-susp (k v) (resume k v)))
          (let ((pctx (srfi/226#%tc-capture-parallel-ctx)))
            (with-exception-catcher
             (lambda (e)
               (or (error-exception? e)
                   (and (uncaught-exception? e)
                        (error-exception? (uncaught-exception-reason e)))))
             (lambda ()
               ;; Ensure a distinct worker thread observes empty st.mc
               (let ((t (make-thread
                         (lambda ()
                           (srfi/226#%tc-with-parallel-ctx
                            pctx
                            (lambda () (perform e-parent-susp 1)))))))
                 (thread-start! t)
                 (thread-join! t)
                 #f))))))
      ;; Subsequent clean parallel task observes zero leaked marks or handlers on pool workers!
      (let ((leaks (make-atomic-fxbox 0)))
        (parallel-vector-map
         (lambda (x)
           (if (continuation-mark-set-first (current-continuation-marks) 'par-trace #f)
               (atomic-fxbox+/fetch! leaks 1))
           (with-exception-catcher
            (lambda (_) #!void)
            (lambda () (perform e-cfg 1) (atomic-fxbox+/fetch! leaks 1)))
           x)
         (make-vector 120 0)
         15)
        (test-equal 0 (atomic-fxbox-ref leaks))))
    (work-stealing-pool-shutdown! pool)))

;;;============================================================================

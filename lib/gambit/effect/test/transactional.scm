;;;============================================================================

;;; File: "transactional.scm"

;;; (gambit effect) -- Transactional dynamic-wind Perform/Resume, Barriers & Dynamic Frame Popping

;;;============================================================================
;;; 12. Transactional Post-dynamic-wind Perform & Generator Yield Safety
;;;     (Single-Thread Exactness + Adaptive-P SMP Torture)

;; 12a. Transactional `perform` across dynamic-wind: after-thunk sees intact
;;      inner handlers & marks; if after-thunk throws caught inside with-handler,
;;      the outer effect handler remains 100% live and uncorrupted.
(let ((outer-eff (make-effect 'dw-perf-outer))
      (inner-eff (make-effect 'dw-perf-inner))
      (after-saw #f))
  (let ((r1
         (with-handler ((outer-eff (k v) (list 'handled v)))
           (with-handler ((tail: inner-eff () 'inner-alive))
             (dynamic-wind
               (lambda () #!void)
               (lambda () (perform outer-eff 42))
               (lambda () (set! after-saw (perform inner-eff)))))))
        (r2
         (with-handler ((outer-eff (k v) (list 'still-live v)))
           (with-exception-catcher
            (lambda (e) (perform outer-eff 7))
            (lambda ()
              (dynamic-wind
                (lambda () #!void)
                (lambda () (perform outer-eff 99))
                (lambda () (error "perform-after-boom"))))))))
    (test-equal '(handled 42) r1)
    (test-equal 'inner-alive after-saw)
    (test-equal '(still-live 7) r2)))

;; 12b. Generator `yield` inside dynamic-wind whose after-thunk throws:
;;      exception delivers cleanly to caller's catcher, generator transitions
;;      atomically to DONE (#!eof), and enclosing prompts return once.
(let ((t-outer (make-continuation-prompt-tag 'gen-dw-after-outer))
      (after-count 0))
  (let ((res
         (call-with-continuation-prompt
          (lambda ()
            (let ((g (make-generator
                      (lambda ()
                        (dynamic-wind
                          (lambda () #!void)
                          (lambda () (perform yield 1))
                          (lambda () (error "gen-dw-after-boom")))))))
              (let ((c (with-exception-catcher
                        (lambda (e) (error-exception-message e))
                        (lambda () (g)))))
                (set! after-count (fx+ after-count 1))
                (list c (g)))))
          t-outer)))
    (test-equal (list "gen-dw-after-boom" #!eof) res)
    (test-equal 1 after-count)))

;; 12c. Adaptive-P SMP concurrent torture mixing transactional dynamic-wind
;;      perform & generator yield faults with concurrent GC.
(let* ((num-threads (max 2 (min 12 (##current-vm-processor-count))))
       (iters 60)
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
                          (let ((eo (make-effect 'smp-dw-eo))
                                (ei (make-effect 'smp-dw-ei)))
                            (let iloop ((i 0) (good #t))
                              (if (fx< i iters)
                                  (let ((saw #f))
                                    (let ((r1
                                           (with-handler ((eo (k v) (fx+ v 1)))
                                             (with-handler ((tail: ei () i))
                                               (dynamic-wind
                                                 (lambda () #!void)
                                                 (lambda () (perform eo i))
                                                 (lambda () (set! saw (perform ei)))))))
                                          (r2
                                           (with-handler ((eo (k v) (fx+ v 10)))
                                             (with-exception-catcher
                                              (lambda (e) (perform eo i))
                                              (lambda ()
                                                (dynamic-wind
                                                  (lambda () #!void)
                                                  (lambda () (perform eo 999))
                                                  (lambda () (error "smp-perf-dw")))))))
                                          (g (make-generator
                                              (lambda ()
                                                (dynamic-wind
                                                  (lambda () #!void)
                                                  (lambda () (perform yield i))
                                                  (lambda () (error "smp-gen-dw")))))))
                                      (let ((c (with-exception-catcher (lambda (e) 'ok) (lambda () (g)))))
                                        (if (and (fx= t 0) (fx= (fxand i 15) 15)) (##gc))
                                        (iloop (fx+ i 1)
                                               (and good
                                                    (fx= r1 (fx+ i 1))
                                                    (fx= saw i)
                                                    (fx= r2 (fx+ i 10))
                                                    (eq? c 'ok)
                                                    (eof-object? (g)))))))
                                  (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                      acc))))))
    (for-each thread-join! threads)
    (test-equal num-threads (atomic-fxbox-ref ok-count))))

;; Public API argument validation: invalid effects, capabilities, and handlers
;; must raise clean Scheme errors rather than crashing under (not safe).
(let ((raises? (lambda (thunk)
                 (with-exception-catcher (lambda (e) #t) (lambda () (thunk) #f)))))
  (test-equal #t (raises? (lambda () (effect-name 123))))
  (test-equal #t (raises? (lambda () (perform 123))))
  (test-equal #t (raises? (lambda () (perform 'not-an-effect))))
  (test-equal #t (raises? (lambda () (perform-cap 123))))
  (test-equal #t (raises? (lambda () (call-with-tail-capability 123 (lambda (c) c)))))
  (test-equal #t (raises? (lambda () (call-with-tail-capability (lambda () 1) 123))))
  (test-equal #t (raises? (lambda () (call-with-suspend-capability 123 (lambda (c) c)))))
  (test-equal #t (raises? (lambda () (call-with-suspend-capability (lambda (k) k) 123))))
  (test-equal #t (raises? (lambda () (call-with-effect-handler 123 #f (lambda () 1)))))
  (test-equal #t (raises? (lambda () (call-with-effect-handler '() 123 (lambda () 1)))))
  (test-equal #t (raises? (lambda () (call-with-effect-handler '() #f 123))))
  (test-equal #t (raises? (lambda () (call-with-effect-handler '((123 456)) #f (lambda () 1))))))

;; Zero-leak consumed one-shot effect-continuation slot clearing across slow paths
;; (0-arg, multi-arg, and nested prompt/mark captures) while preserving multishot slots.
(let ((e0 (make-effect 'zero-leak-e0))
      (e-inner (make-effect 'zero-leak-inner))
      (saved-0 #f)
      (saved-2 #f)
      (saved-nested #f)
      (saved-multi #f))
  ;; 0-arg one-shot resume clears all 6 captured slots
  (test-equal 'ok-0
    (with-handler ((e0 (k) (set! saved-0 k) (resume k)))
      (call-with-values (lambda () (perform e0)) (lambda () 'ok-0))))
  (test-equal #f (##structure-ref saved-0 1 (##structure-type saved-0) #f))
  (test-equal #f (##structure-ref saved-0 2 (##structure-type saved-0) #f))
  (test-equal '() (##structure-ref saved-0 3 (##structure-type saved-0) #f))
  (test-equal '() (##structure-ref saved-0 4 (##structure-type saved-0) #f))
  (test-equal '() (##structure-ref saved-0 5 (##structure-type saved-0) #f))
  (test-equal #f (##structure-ref saved-0 6 (##structure-type saved-0) #f))
  ;; 2-arg one-shot resume clears all 6 captured slots
  (test-equal 30
    (with-handler ((e0 (k) (set! saved-2 k) (resume k 10 20)))
      (call-with-values (lambda () (perform e0)) (lambda (a b) (fx+ a b)))))
  (test-equal #f (##structure-ref saved-2 1 (##structure-type saved-2) #f))
  (test-equal #f (##structure-ref saved-2 6 (##structure-type saved-2) #f))
  ;; Nested-prompt + continuation-mark one-shot resume clears all 6 slots
  (test-equal '(42 mark-v)
    (with-handler ((e0 (k) (set! saved-nested k) (resume k 42)))
      (with-handler ((e-inner (k v) (resume k v)))
        (with-continuation-mark 'k 'mark-v
          (let ((x (perform e0)))
            (call-with-immediate-continuation-mark 'k (lambda (v) (list x v))))))))
  (test-equal #f (##structure-ref saved-nested 1 (##structure-type saved-nested) #f))
  (test-equal '() (##structure-ref saved-nested 3 (##structure-type saved-nested) #f))
  (test-equal '() (##structure-ref saved-nested 4 (##structure-type saved-nested) #f))
  (test-equal '() (##structure-ref saved-nested 5 (##structure-type saved-nested) #f))
  ;; Multishot promoted continuation preserves slots across multiple replays
  (test-equal '(10 20)
    (with-handler ((e0 (k)
                     (set! saved-multi k)
                     (list (resume-multishot k 10) (resume k 20))))
      (perform e0)))
  (test-assert (not (eq? #f (##structure-ref saved-multi 1 (##structure-type saved-multi) #f)))))

;; Generator caller metacontinuation/handler-chain detachment on yield and completion:
;; suspended generator detaches caller mc-cell/h-cell cdr between yields, and finished
;; generator clears all reusable cells.
(let ((g (make-generator
          (lambda ()
            (perform yield 'y1)
            (perform yield 'y2)
            (perform yield 'y3)))))
  (let ((gen (##closure-ref g 1)))
    (call-with-continuation-prompt
     (lambda ()
       (test-equal 'y1 (g))
       (test-equal 'y2 (g))
       ;; While suspended after Yield #2, caller mc-cell/h-cell cdr MUST be detached
       (test-equal '() (cdr (##structure-ref gen 5 (##structure-type gen) #f)))
       (test-equal '() (cdr (##structure-ref gen 6 (##structure-type gen) #f)))
       (test-equal 'y3 (g))
       (test-equal #!eof (g))))
    ;; After completion (DONE), all reusable cells on %generator MUST be cleared
    (test-equal #f (##structure-ref gen 2 (##structure-type gen) #f))
    (test-equal #f (##structure-ref gen 3 (##structure-type gen) #f))
    (test-equal #f (##structure-ref gen 5 (##structure-type gen) #f))
    (test-equal #f (##structure-ref gen 6 (##structure-type gen) #f))
    (test-equal #!eof (g))))

;;;============================================================================
;;; Transactional Effect Resume & Generator Resumption Across dynamic-wind & Barriers

;; Resuming an effect continuation across caller dynamic-wind must not pollute
;; the caller's after-thunk with the suspended body's marks or effect handlers.
(let ((inner-eff (make-effect 'dw-inner-eff))
      (outer-eff (make-effect 'dw-outer-eff))
      (log '()))
  (let ((res
         (with-handler ((outer-eff (k v)
                          (dynamic-wind
                            (lambda () #!void)
                            (lambda () (resume k v))
                            (lambda ()
                              (set! log
                                    (cons (list
                                           (continuation-mark-set->list
                                            (current-continuation-marks) 'ek)
                                           (with-exception-catcher
                                            (lambda (e) 'no-inner-handler)
                                            (lambda () (perform inner-eff 77))))
                                          log))))))
           (with-handler ((inner-eff (k v) (list 'zombie-inner-handler v)))
             (with-continuation-mark 'ek 'from-suspended-body
               (perform outer-eff 42))))))
    (test-equal 42 res)
    (test-equal '((() no-inner-handler) (() no-inner-handler)) (reverse log))))

;; Resuming an effect continuation across caller dynamic-wind whose after-thunk
;; throws rolls back cleanly without leaking suspended marks or handlers.
(let ((e1 (make-effect 'dw-throw-e1))
      (e2 (make-effect 'dw-throw-e2)))
  (let ((res
         (with-handler ((e1 (k v)
                          (with-exception-catcher
                           (lambda (e)
                             (list 'caught-after
                                   (continuation-mark-set->list
                                    (current-continuation-marks) 'ek)
                                   (with-exception-catcher
                                    (lambda (e) 'no-e2)
                                    (lambda () (perform e2 1)))))
                           (lambda ()
                             (dynamic-wind
                               (lambda () #!void)
                               (lambda () (resume k v))
                               (lambda () (error "resume-after-boom")))))))
           (with-handler ((e2 (k v) (list 'zombie-e2 v)))
             (with-continuation-mark 'ek 'suspended-mark
               (perform e1 10))))))
    (test-equal '(caught-after () no-e2) res)))

;; Continuation barrier remains strictly enforced across one-shot resume,
;; multi-shot resume, and generator resumption.
(let ((e-outer (make-effect 'bar-e-outer))
      (e-inner (make-effect 'bar-e-inner)))
  ;; One-shot resume inside barrier cannot suspend past barrier
  (test-equal 'barrier-enforced
    (with-handler ((e-outer (k v) 'barrier-bypassed))
      (with-handler ((e-inner (k v)
                       (call-with-continuation-barrier
                        (lambda ()
                          (with-exception-catcher
                           (lambda (e) 'barrier-enforced)
                           (lambda () (resume k v)))))))
        (perform e-inner 1)
        (perform e-outer 2))))

  ;; Multi-shot resume inside barrier cannot suspend past barrier on any replay
  (test-equal '(barrier-enforced barrier-enforced)
    (with-handler ((e-outer (k v) 'barrier-bypassed))
      (with-handler ((e-inner (k v)
                       (list
                        (call-with-continuation-barrier
                         (lambda ()
                           (with-exception-catcher
                            (lambda (e) 'barrier-enforced)
                            (lambda () (resume-multishot k v)))))
                        (call-with-continuation-barrier
                         (lambda ()
                           (with-exception-catcher
                            (lambda (e) 'barrier-enforced)
                            (lambda () (resume-multishot k v))))))))
        (perform e-inner 1)
        (perform e-outer 2))))

  ;; Generator resumed inside a barrier cannot suspend to an outer handler past the barrier
  (let ((g (make-generator
            (lambda ()
              (perform yield 'first)
              (perform e-outer 'try-escape)))))
    (test-equal 'first (g))
    (test-equal 'gen-barrier-enforced
      (with-handler ((e-outer (k v) 'gen-barrier-bypassed))
        (call-with-continuation-barrier
         (lambda ()
           (with-exception-catcher
            (lambda (e) 'gen-barrier-enforced)
            (lambda () (g)))))))))

;; Adaptive-P SMP torture: concurrent effect resume & generator resumption
;; across continuation barriers and dynamic-wind interleaved with GC.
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
                          (let ((eo (make-effect 'smp-eo))
                                (ei (make-effect 'smp-ei)))
                            (let rloop ((r 0) (good #t))
                              (if (fx< r rounds)
                                  (let ((after-clean #t))
                                    (let ((v1
                                           (with-handler ((eo (k v)
                                                            (dynamic-wind
                                                              (lambda () #!void)
                                                              (lambda () (resume k v))
                                                              (lambda ()
                                                                (with-exception-catcher
                                                                 (lambda (e) #!void)
                                                                 (lambda ()
                                                                   (perform ei 0)
                                                                   (set! after-clean #f)))))))
                                             (with-handler ((ei (k v) 'hijacked))
                                               (perform eo r))))
                                          (v2
                                           (with-handler ((eo (k v) 'bypassed))
                                             (with-handler ((ei (k v)
                                                              (call-with-continuation-barrier
                                                               (lambda ()
                                                                 (with-exception-catcher
                                                                  (lambda (e) 'blocked)
                                                                  (lambda () (resume k v)))))))
                                               (perform ei 1)
                                               (perform eo 2)))))
                                      (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                      (rloop (fx+ r 1)
                                             (and good after-clean (fx= v1 r) (eq? v2 'blocked)))))
                                  (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                      acc))))))
    (for-each thread-join! threads)
    (test-equal num-threads (atomic-fxbox-ref ok-count))))

;;;============================================================================
;;; Tail-Resumptive Handler Dynamic Frame Popping Across Continuation Replay

;; Exiting a tail-resumptive handler inside a resumed composable or effect
;; continuation (both normally, inside return clauses, and via exception unwind)
;; must dynamically pop only its own frame, preserving resumer-installed outer
;; handlers and never resurrecting dead capture-site handlers.
(let ((e-tail (make-effect 'dynpop-tail))
      (e-outer (make-effect 'dynpop-outer))
      (e-res-a (make-effect 'dynpop-res-a))
      (e-res-b (make-effect 'dynpop-res-b))
      (e-zombie (make-effect 'dynpop-zombie))
      (tag (make-continuation-prompt-tag 'dynpop-tag))
      (saved-k #f))
  ;; 1. Composable continuation captured inside tail handler under capture-site e-zombie
  (with-handler ((tail: e-zombie (x) (list 'zombie x)))
    (call-with-continuation-prompt
     (lambda ()
       (let ((a (with-handler ((tail: e-tail (x) (+ x 1))
                               (return: (v)
                                 (list v
                                       (with-exception-catcher
                                        (lambda (e) 'no-res-in-ret)
                                        (lambda () (perform e-res-a v))))))
                  (let ((v (call-with-composable-continuation
                            (lambda (k) (set! saved-k k) 0)
                            tag)))
                    (+ v (perform e-tail 10))))))
         (list a
               (with-exception-catcher (lambda (e) 'no-res-after) (lambda () (perform e-res-a 99)))
               (with-exception-catcher (lambda (e) 'no-zombie) (lambda () (perform e-zombie 77))))))
     tag))
  (test-equal '((16 (res-a 16)) (res-a 99) no-zombie)
    (with-handler ((tail: e-res-a (x) (list 'res-a x)))
      (saved-k 5)))

  ;; 2. Pure (gambit effect) multi-shot resume under distinct resumer handlers
  (test-equal '((16 (res-a 88)) (21 (res-b 88)))
    (with-handler ((e-outer (k v)
                     (list
                      (with-handler ((tail: e-res-a (x) (list 'res-a x)))
                        (resume-multishot k v))
                      (with-handler ((tail: e-res-b (x) (list 'res-b x)))
                        (resume-multishot k (+ v 5))))))
      (let ((a (with-handler ((tail: e-tail (x) (+ x 1)))
                 (+ (perform e-outer 5) (perform e-tail 10)))))
        (list a
              (with-exception-catcher
               (lambda (e)
                 (with-exception-catcher
                  (lambda (e2) 'neither)
                  (lambda () (perform e-res-b 88))))
               (lambda () (perform e-res-a 88)))))))

  ;; 3. Exception unwind out of tail-resumptive handler after resume preserves resumer handler
  (test-equal '(res-a 55)
    (with-handler ((e-outer (k v)
                     (with-handler ((tail: e-res-a (x) (list 'res-a x)))
                       (resume k v))))
      (with-exception-catcher
       (lambda (e) (perform e-res-a 55))
       (lambda ()
         (with-handler ((tail: e-tail (x) (+ x 1)))
           (perform e-outer 5)
           (error "tail-unwind-after-resume")))))))

;; Adaptive-P SMP torture: concurrent multi-shot tail-handler replay under
;; distinct resumer handlers + exception unwind + GC.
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
                          (let ((et (make-effect 'smp-dt))
                                (eo (make-effect 'smp-do))
                                (er (make-effect 'smp-dr))
                                (ez (make-effect 'smp-dz)))
                            (let rloop ((r 0) (good #t))
                              (if (fx< r rounds)
                                  (let ((res
                                         (with-handler ((eo (k v)
                                                          (with-handler ((tail: er (x) (fx+ x r)))
                                                            (resume k v))))
                                           (let ((a (with-handler ((tail: et (x) (fx+ x 1)))
                                                      (fx+ (perform eo 10) (perform et 5)))))
                                             (fx+ a (perform er 100)))))
                                        (res2
                                         (with-handler ((eo (k v)
                                                          (with-handler ((tail: er (x) (fx+ x 1)))
                                                            (resume k v))))
                                           (with-exception-catcher
                                            (lambda (e) (perform er r))
                                            (lambda ()
                                              (with-handler ((tail: et (x) x))
                                                (perform eo 0)
                                                (error "smp-tail-boom")))))))
                                    (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                    (rloop (fx+ r 1)
                                           (and good
                                                (fx= res (fx+ 116 r))
                                                (fx= res2 (fx+ r 1)))))
                                  (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                      acc))))))
    (for-each thread-join! threads)
    (test-equal num-threads (atomic-fxbox-ref ok-count))))

;;;============================================================================
;;; Transactional Exception Unwinding Across Chained Tail Handlers & Capabilities

(let ()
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
       (lambda (e) (error-exception? e))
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
       (lambda () (perform-cap leaked-cap 7) #f)))))

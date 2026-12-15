;;;============================================================================

;;; File: "scope-and-capabilities.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================
;;; Zero-Capture Tail-Resumptive Continuable-Exception Parity, Lexical Tail-
;;; Capability Scope Safety, and Raw call/1cc Cross-Prompt Restore Hooks

(let ()
  (define (raises-err? thunk)
    (with-exception-catcher (lambda (e) #t) (lambda () (thunk) #f)))

  ;; 1. Tail-resumptive with-handler preserves continuable exceptions (with-exception-handler),
  ;;    hiding the inner handler during outer eh execution and restoring it upon return.
  (let ((e (make-effect 'tail-cont-exc))
        (saw-in-outer #f))
    (test-equal 143
      (with-exception-handler
       (lambda (ex) (fx+ ex 100))
       (lambda ()
         (with-handler ((tail: e (v) v))
           (fx+ 1 (raise 42))))))
    (test-equal 240
      (with-handler ((tail: e (v) (list 'outer v)))
        (with-exception-handler
         (lambda (ex)
           (set! saw-in-outer (perform e ex))
           (fx+ ex 100))
         (lambda ()
           (with-handler ((tail: e (v) (fx* v 2)))
             (let ((r (raise 20)))
               (perform e r)))))))
    (test-equal '(outer 20) saw-in-outer)
    ;; Also inside an enclosing SRFI-226 prompt trampoline (zero-overhead path)
    (let ((pt (make-continuation-prompt-tag 'tail-tramp-cont)))
      (test-equal 240
        (with-exception-handler
         (lambda (ex) (fx+ ex 100))
         (lambda ()
           (call-with-continuation-prompt
            (lambda ()
              (with-handler ((tail: e (v) (fx* v 2)))
                (let ((r (raise 20)))
                  (perform e r))))
            pt))))
      ;; Escaping exception inside prompt leaves handler stack clean
      (test-equal 'caught-esc
        (with-exception-catcher
         (lambda (ex) ex)
         (lambda ()
           (call-with-continuation-prompt
            (lambda ()
              (with-handler ((tail: e (v) 'leaked))
                (raise 'caught-esc)))
            pt))))
      (test-equal #t (raises-err? (lambda () (perform e 1))))))

  ;; 2. Lexical tail-capability scope safety across normal exit, exceptions,
  ;;    continuable exceptions, non-local aborts, and multi-shot replay.
  (let ((escaped #f)
        (escaped-exc #f)
        (escaped-ab #f)
        (pt (make-continuation-prompt-tag 'cap-ab-pt))
        (e-out (make-effect 'cap-out-susp)))
    ;; Normal exit invalidates escaped tail capability
    (test-equal 15
      (call-with-tail-capability
       (lambda (x) (fx+ x 5))
       (lambda (cap)
         (set! escaped cap)
         (perform-cap cap 10))))
    (test-equal #t (raises-err? (lambda () (perform-cap escaped 10))))

    ;; Escaping exception invalidates escaped tail capability
    (test-equal 'cap-boom
      (with-exception-catcher
       (lambda (ex) ex)
       (lambda ()
         (call-with-tail-capability
          (lambda (x) x)
          (lambda (cap)
            (set! escaped-exc cap)
            (raise 'cap-boom))))))
    (test-equal #t (raises-err? (lambda () (perform-cap escaped-exc 1))))

    ;; Continuable exception disables cap during outer eh and re-enables on return
    (let ((outer-blocked #f))
      (test-equal 220
        (with-exception-handler
         (lambda (ex)
           (set! outer-blocked (raises-err? (lambda () (perform-cap (cdr ex) 1))))
           (fx+ (car ex) 100))
         (lambda ()
           (call-with-tail-capability
            (lambda (x) (fx* x 2))
            (lambda (cap)
              (let ((v (raise (cons 10 cap))))
                (perform-cap cap v)))))))
      (test-equal #t outer-blocked))

    ;; Non-local abort invalidates escaped tail capability
    (test-equal 'aborted-cap
      (call-with-continuation-prompt
       (lambda ()
         (call-with-tail-capability
          (lambda (x) x)
          (lambda (cap)
            (set! escaped-ab cap)
            (abort-current-continuation pt 'aborted-cap))))
       pt
       (lambda (v) v)))
    (test-equal #t (raises-err? (lambda () (perform-cap escaped-ab 1))))

    ;; Outer suspending perform disables cap during handler ('suspend) and
    ;; re-enables across multi-shot resume-multishot ('restore)!
    (let ((handler-blocked #f)
          (escaped-ms #f))
      (test-equal '(110 120)
        (with-handler ((e-out (k cap)
                         (set! handler-blocked (raises-err? (lambda () (perform-cap cap 1))))
                         (list (resume-multishot k 10)
                               (resume-multishot k 20))))
          (call-with-tail-capability
           (lambda (x) (fx+ x 100))
           (lambda (cap)
             (set! escaped-ms cap)
             (let ((v (perform e-out cap)))
               (perform-cap cap v))))))
      (test-equal #t handler-blocked)
      (test-equal #t (raises-err? (lambda () (perform-cap escaped-ms 1))))))

  ;; 3. Promoted raw call/1cc divergent jump restores re-entered tail-capability
  ;;    guard cleanly via exact LCA diff.
  (let ((absent (make-continuation-prompt-tag 'raw-cap-absent))
        (pt-a (make-continuation-prompt-tag 'raw-cap-a))
        (pt-b (make-continuation-prompt-tag 'raw-cap-b))
        (saved-k #f)
        (shot 0)
        (out '()))
    (call-with-continuation-prompt
     (lambda ()
       (call-with-tail-capability
        (lambda (x) (fx+ x 1000))
        (lambda (cap)
          (let ((v (call/1cc (lambda (k)
                               (promote-one-shot-continuation! k)
                               (set! saved-k k)
                               1)
                             absent)))
            (set! out (cons (perform-cap cap v) out))))))
     pt-a)
    (if (fx= shot 0)
        (begin
          (set! shot 1)
          (call-with-continuation-prompt
           (lambda () (saved-k 2))
           pt-b)))
    (test-equal '(1002 1001) out))

  ;; 4. Adaptive-P SMP torture combining tail-resumptive continuable exceptions,
  ;;    lexical tail-capability scope checks across aborts & multi-shot replay + ##gc.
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
                            (let ((e1 (make-effect 'smp-c-e1))
                                  (e2 (make-effect 'smp-c-e2)))
                              (let rloop ((r 0) (good #t))
                                (if (fx< r rounds)
                                    (let* ((r1 (with-exception-handler
                                                (lambda (ex) (fx+ ex 10))
                                                (lambda ()
                                                  (with-handler ((tail: e1 (x) (fx* x 2)))
                                                    (perform e1 (raise r))))))
                                           (esc #f)
                                           (r2 (with-handler ((e2 (k cap)
                                                                (list (resume-multishot k r)
                                                                      (resume-multishot k (fx+ r 1)))))
                                                 (call-with-tail-capability
                                                  (lambda (x) (fx+ x 5))
                                                  (lambda (cap)
                                                    (set! esc cap)
                                                    (perform-cap cap (perform e2 cap))))))
                                           (dead? (raises-err? (lambda () (perform-cap esc 0)))))
                                      (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                      (rloop (fx+ r 1)
                                             (and good
                                                  (fx= r1 (fx* (fx+ r 10) 2))
                                                  (equal? r2 (list (fx+ r 5) (fx+ r 6)))
                                                  dead?)))
                                    (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                        acc))))))
      (for-each thread-join! threads)
      (test-equal num-threads (atomic-fxbox-ref ok-count))))

  ;; 7. Tail capability inside prompt + non-trampoline with-exception-catcher or
  ;;    with-exception-handler MUST pop its unwind-guard before delegating to the
  ;;    catcher (zero stale guard leak on prompt return) and restore it on
  ;;    continuable return.
  (let ((leaked-cap #f)
        (mid-dead #f)
        (pt (make-continuation-prompt-tag 'cap-catcher-pt)))
    (test-equal 'caught-cap
      (call-with-continuation-prompt
       (lambda ()
         (with-exception-catcher
          (lambda (e) e)
          (lambda ()
            (call-with-tail-capability
             (lambda (x) (fx+ x 1))
             (lambda (cap)
               (set! leaked-cap cap)
               (raise 'caught-cap))))))
       pt))
    (test-equal #t (raises-err? (lambda () (perform-cap leaked-cap 1))))

    ;; With return: clause inside suspending with-handler as well
    (let ((e-ret (make-effect 'cap-ret-eff)))
      (test-equal '(wrapped caught-ret)
        (with-handler ((e-ret (k) (resume k #f))
                       (return: (v) (list 'wrapped v)))
          (with-exception-catcher
           (lambda (e) e)
           (lambda ()
             (call-with-tail-capability
              (lambda (x) x)
              (lambda (cap) (raise 'caught-ret))))))))

    ;; Continuable exception inside prompt + inner with-exception-handler restores
    ;; guard-frame so a subsequent abort still deactivates the capability!
    (let ((c2 #f))
      (test-equal 'aborted-after-cont
        (call-with-continuation-prompt
         (lambda ()
           (with-exception-handler
            (lambda (e)
              (set! mid-dead (raises-err? (lambda () (perform-cap c2 0))))
              (fx+ e 10))
            (lambda ()
              (call-with-tail-capability
               (lambda (x) (fx* x 2))
               (lambda (cap)
                 (set! c2 cap)
                 (let ((v (perform-cap cap (raise 5))))
                   (test-equal 30 v)
                   (abort-current-continuation pt 'aborted-after-cont)))))))
         pt
         (lambda (v) v)))
      (test-equal #t mid-dead)
      (test-equal #t (raises-err? (lambda () (perform-cap c2 0)))))))

;;;============================================================================
;;; Tail-Resumptive Deep-Handler Delegation, Dynamic Scope Isolation &
;;; Cross-Extent Suspend/Resume Splicing

(let ()
  (define ask (make-effect 'tail-del-ask))
  (define e1 (make-effect 'tail-del-e1))
  (define e2 (make-effect 'tail-del-e2))
  (define e3 (make-effect 'tail-del-e3))

  ;; 1. Tail-resumptive handler delegating same effect to outer handler (zero self-recursion!)
  (test-equal 11
    (with-handler ((tail: ask () 10))
      (with-handler ((tail: ask () (fx+ 1 (perform ask))))
        (perform ask))))

  ;; 3-level tail delegation chain
  (test-equal 111
    (with-handler ((tail: ask () 100))
      (with-handler ((tail: ask () (fx+ 10 (perform ask))))
        (with-handler ((tail: ask () (fx+ 1 (perform ask))))
          (perform ask)))))

  ;; 2. Outer tail handler dynamic scope isolation: inner e2 handler MUST NOT hijack
  ;;    outer tail e1 handler when e1 performs e2!
  (test-equal '(outer-e2 inner-e2)
    (with-handler ((tail: e2 () 'outer-e2))
      (with-handler ((tail: e1 () (perform e2)))
        (with-handler ((tail: e2 () 'inner-e2))
          (list (perform e1) (perform e2))))))

  ;; 3. Mixed handler block (tail: e1 + suspend e2): tail e1 delegates cleanly to outer e1!
  (test-equal 21
    (with-handler ((tail: e1 () 20))
      (with-handler ((tail: e1 () (fx+ 1 (perform e1)))
                     (e2 (k) (resume k 0)))
        (perform e1))))

  ;; 4. Outer tail handler performing a SUSPENDING outer effect resumed in a DIFFERENT
  ;;    dynamic extent with an extra resumer handler e3: preserves BOTH inner e2 AND e3!
  (let ((saved-k #f))
    (test-equal '(from-outer-e2 from-inner-e2 from-resumer-e3)
      (let ((first
             (with-handler ((e2 (k) (set! saved-k k) 'suspended))
               (with-handler ((tail: e1 () (perform e2)))
                 (with-handler ((tail: e2 () 'from-inner-e2))
                   (let ((a (perform e1))
                         (b (perform e2))
                         (c (perform e3)))
                     (list a b c)))))))
        (test-equal 'suspended first)
        (with-handler ((tail: e3 () 'from-resumer-e3))
          (resume saved-k 'from-outer-e2)))))

  ;; 5. Tail handler delegation + continuable exception preserves outer scope & value!
  (test-equal 106
    (with-exception-handler
     (lambda (e) (fx+ e 100))
     (lambda ()
       (with-handler ((tail: ask () (raise 5)))
         (with-handler ((tail: ask () (fx+ 1 (perform ask))))
           (perform ask))))))

  ;; 6. Tail handler raising an escaping exception caught by an INNER catcher
  ;;    preserves the outer tail handler while popping inner handlers!
  (test-equal '(boom outer-ok from-e2-still-live)
    (let ((flag #f))
      (with-handler ((tail: e1 () 'outer-ok))
        (with-handler ((tail: e2 ()
                         (if flag 'from-e2-still-live (raise 'boom))))
          (with-exception-catcher
           (lambda (e)
             (set! flag #t)
             (list e (perform e1) (perform e2)))
           (lambda ()
             (with-handler ((tail: e1 () 'inner-bad))
               (perform e2))))))))

  ;; 7. Adaptive-P SMP torture: concurrent delegated tail handlers + suspending
  ;;    outer resume + continuable exceptions with ##gc.
  (let* ((num-threads (max 2 (min 8 (##current-vm-processor-count))))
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
                            (let ((ea (make-effect 'smp-td-a))
                                  (eb (make-effect 'smp-td-b)))
                              (let rloop ((r 0) (good #t))
                                (if (fx< r rounds)
                                    (let* ((r1 (with-handler ((tail: ea (x) (fx+ x 10)))
                                                 (with-handler ((tail: ea (x) (fx+ 1 (perform ea x))))
                                                   (perform ea r))))
                                           (r2 (with-handler ((eb (k) (resume k 'outer)))
                                                 (with-handler ((tail: ea () (perform eb)))
                                                   (with-handler ((tail: eb () 'inner))
                                                     (list (perform ea) (perform eb))))))
                                           (r3 (with-exception-handler
                                                (lambda (ex) (fx+ ex 100))
                                                (lambda ()
                                                  (with-handler ((tail: ea () (raise r)))
                                                    (with-handler ((tail: ea () (fx+ 1 (perform ea))))
                                                      (perform ea)))))))
                                      (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                      (rloop (fx+ r 1)
                                             (and good
                                                  (fx= r1 (fx+ r 11))
                                                  (equal? r2 '(outer inner))
                                                  (fx= r3 (fx+ r 101)))))
                                    (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                        acc))))))
      (for-each thread-join! threads)
      (test-equal num-threads (atomic-fxbox-ref ok-count)))))

;;;============================================================================
;;; Lexical Tail-Capability Creation-Site Dynamic Scope Isolation,
;;; Cross-Extent Splicing & Exception/Continuable Coherency

(let ()
  (define e2 (make-effect 'tail-cap-iso-e2))
  (define e3 (make-effect 'tail-cap-iso-e3))
  (define (raises-unhandled? thunk)
    (with-exception-catcher (lambda (_) #t) (lambda () (thunk) #f)))

  ;; 1. Outer tail capability MUST execute in its creation-site handler stack,
  ;;    never hijacked by an inner with-handler for the same effect.
  (test-equal '(outer-e2 inner-e2)
    (with-handler ((tail: e2 () 'outer-e2))
      (call-with-tail-capability
       (lambda () (perform e2))
       (lambda (cap)
         (with-handler ((tail: e2 () 'inner-e2))
           (list (perform-cap cap) (perform e2)))))))

  ;; 2. Top-level tail capability (empty creation-site handler stack) MUST NOT
  ;;    be hijacked by an inner handler installed inside its body.
  (test-equal #t
    (call-with-tail-capability
     (lambda () (perform e2))
     (lambda (cap)
       (with-handler ((tail: e2 () 'inner-e2))
         (raises-unhandled? (lambda () (perform-cap cap)))))))

  ;; 3. Tail capability performing an outer SUSPENDING effect resumed under an
  ;;    extra resumer handler preserves BOTH the inner handler AND resumer handler.
  (let ((saved-k #f))
    (test-equal '(from-outer-e2 from-inner-e2 from-resumer-e3)
      (let ((first
             (with-handler ((e2 (k) (set! saved-k k) 'suspended))
               (call-with-tail-capability
                (lambda () (perform e2))
                (lambda (cap)
                  (with-handler ((tail: e2 () 'from-inner-e2))
                    (let ((a (perform-cap cap))
                          (b (perform e2))
                          (c (perform e3)))
                      (list a b c))))))))
        (test-equal 'suspended first)
        (with-handler ((tail: e3 () 'from-resumer-e3))
          (resume saved-k 'from-outer-e2)))))

  ;; 4. Tail capability whose own body was suspended and resumed under an extra
  ;;    resumer handler sees the resumer handler while staying isolated from
  ;;    inner handlers installed after resume.
  (let ((e-susp (make-effect 'tail-cap-iso-susp))
        (saved-k #f))
    (test-equal '((outer-e2 from-resumer-e3) inner-e2)
      (let ((first
             (with-handler ((e-susp (k) (set! saved-k k) 'suspended))
               (with-handler ((tail: e2 () 'outer-e2))
                 (call-with-tail-capability
                  (lambda () (list (perform e2) (perform e3)))
                  (lambda (cap)
                    (let ((_ (perform e-susp)))
                      (with-handler ((tail: e2 () 'inner-e2))
                        (list (perform-cap cap) (perform e2))))))))))
        (test-equal 'suspended first)
        (with-handler ((tail: e3 () 'from-resumer-e3))
          (resume saved-k 'go)))))

  ;; 5. Escaping exception raised inside isolated tail-cap caught by an inner
  ;;    catcher pops the inner handler while keeping the capability live and
  ;;    outer handler intact.
  (test-equal '(cap-boom outer-e2 cap-still-live)
    (let ((flag #f))
      (with-handler ((tail: e2 () 'outer-e2))
        (call-with-tail-capability
         (lambda () (if flag 'cap-still-live (raise 'cap-boom)))
         (lambda (cap)
           (with-exception-catcher
            (lambda (ex)
              (set! flag #t)
              (list ex (perform e2) (perform-cap cap)))
            (lambda ()
              (with-handler ((tail: e2 () 'inner-bad))
                (perform-cap cap)))))))))

  ;; 6. Continuable exception raised inside isolated tail-cap preserves creation-site
  ;;    scope after recovery AND restores inner handler on return.
  (test-equal '((105 outer-e2) inner-e2)
    (with-exception-handler
     (lambda (ex) (fx+ ex 100))
     (lambda ()
       (with-handler ((tail: e2 () 'outer-e2))
         (call-with-tail-capability
          (lambda ()
            (let ((v (raise 5)))
              (list v (perform e2))))
          (lambda (cap)
            (with-handler ((tail: e2 () 'inner-e2))
              (list (perform-cap cap) (perform e2)))))))))

  ;; 7. Multiple values returned through isolated tail-cap are preserved intact.
  (test-equal '((outer-e2 10 20) inner-e2)
    (with-handler ((tail: e2 () 'outer-e2))
      (call-with-tail-capability
       (lambda (x y) (values (perform e2) x y))
       (lambda (cap)
         (with-handler ((tail: e2 () 'inner-e2))
           (let ((mv (call-with-values (lambda () (perform-cap cap 10 20)) list)))
             (list mv (perform e2))))))))

  ;; 8. Adaptive-P SMP torture: concurrent isolated tail-capabilities with
  ;;    cross-extent resume, continuable exceptions, and ##gc.
  (let* ((num-threads (max 2 (min 8 (##current-vm-processor-count))))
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
                            (let ((ea (make-effect 'smp-tc-a))
                                  (eb (make-effect 'smp-tc-b)))
                              (let rloop ((r 0) (good #t))
                                (if (fx< r rounds)
                                    (let* ((r1 (with-handler ((tail: ea () 'outer))
                                                 (call-with-tail-capability
                                                  (lambda () (perform ea))
                                                  (lambda (cap)
                                                    (with-handler ((tail: ea () 'inner))
                                                      (list (perform-cap cap) (perform ea)))))))
                                           (r2 (with-handler ((ea (k) (resume k (fx+ r 10))))
                                                 (call-with-tail-capability
                                                  (lambda () (perform ea))
                                                  (lambda (cap)
                                                    (with-handler ((tail: ea () 'inner))
                                                      (list (perform-cap cap) (perform ea)))))))
                                           (r3 (with-exception-handler
                                                (lambda (ex) (fx+ ex 100))
                                                (lambda ()
                                                  (with-handler ((tail: eb () 'outer-b))
                                                    (call-with-tail-capability
                                                     (lambda () (list (raise r) (perform eb)))
                                                     (lambda (cap)
                                                       (with-handler ((tail: eb () 'inner-b))
                                                         (list (perform-cap cap) (perform eb))))))))))
                                      (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                      (rloop (fx+ r 1)
                                             (and good
                                                  (equal? r1 '(outer inner))
                                                  (equal? r2 (list (fx+ r 10) 'inner))
                                                  (equal? r3 (list (list (fx+ r 100) 'outer-b) 'inner-b)))))
                                    (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                        acc))))))
      (for-each thread-join! threads)
      (test-equal num-threads (atomic-fxbox-ref ok-count)))))

;;;============================================================================
;;; Re-Based Inner Effect Handlers & Generators Across Cross-Extent Resumption

(let ()
  (define e-out (make-effect 'rb-eff-out))
  (define e-in  (make-effect 'rb-eff-in))
  (define e-res (make-effect 'rb-eff-res))

  ;; 1. Returning from a replayed inner suspending handler inside a resumed
  ;;    outer effect continuation MUST preserve all resumer effect handlers.
  (let ((saved-k #f))
    (test-equal 'suspended
      (with-handler ((e-out (k) (set! saved-k k) 'suspended))
        (let ((v (with-handler ((e-in (k) (resume k 'inner-ok)))
                   (list (perform e-out) (perform e-in)))))
          (list v (perform e-res)))))
    (test-equal '((from-outer inner-ok) from-resumer-1)
      (with-handler ((tail: e-res () 'from-resumer-1))
        (resume-multishot saved-k 'from-outer)))
    (test-equal '((from-outer-2 inner-ok) from-resumer-2)
      (with-handler ((tail: e-res () 'from-resumer-2))
        (resume-multishot saved-k 'from-outer-2))))

  ;; 2. Returning from an inner handler with return: clause inside a resumed
  ;;    outer effect continuation preserves resumer handlers and continuation marks.
  (let ((saved-k #f))
    (test-equal 'suspended
      (with-handler ((e-out (k) (set! saved-k k) 'suspended))
        (with-continuation-mark 'mk 'outer-mk
          (let ((v (with-handler ((e-in (k) (resume k 7))
                                  (return: (x) (fx* x 10)))
                     (fx+ (perform e-out) (perform e-in)))))
            (list v
                  (perform e-res)
                  (continuation-mark-set->list (current-continuation-marks) 'mk))))))
    (test-equal '(100 from-resumer (outer-mk resumer-mk))
      (with-handler ((tail: e-res () 'from-resumer))
        (with-continuation-mark 'mk 'resumer-mk
          (resume saved-k 3)))))

  ;; 3. Generator slow-path yield inside inner suspending handler, resumed under
  ;;    different resumer handlers on each step, preserves resumer handlers!
  (let ((g (make-generator
            (lambda ()
              (with-handler ((e-in (k) (resume k 'in-val)))
                (perform yield (perform e-in)))
              (perform yield (perform e-res))))))
    (test-equal 'in-val (g))
    (test-equal 'resumer-step-2
      (with-handler ((tail: e-res () 'resumer-step-2))
        (g)))
    (test-equal #!eof (g)))

  ;; 4. Adaptive-P SMP torture: concurrent multi-shot effect resumption of a
  ;;    shared continuation with nested inner suspending handlers across
  ;;    distinct per-thread resumer handlers with ##gc.
  (let* ((num-threads (max 2 (min 8 (##current-vm-processor-count))))
         (rounds 30)
         (shared-k #f)
         (ok-count (make-atomic-fxbox 0)))
    (with-handler ((e-out (k) (set! shared-k k) 'suspended))
      (let ((v (with-handler ((e-in (k) (resume k 5)))
                 (fx+ (perform e-out) (perform e-in)))))
        (list v (perform e-res))))
    (let ((threads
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
                                  (let* ((tag (fx+ (fx* t 100) r))
                                         (res
                                          (with-handler ((tail: e-res () tag))
                                            (resume-multishot shared-k r))))
                                    (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                    (rloop (fx+ r 1)
                                           (and good
                                                (equal? res (list (fx+ r 5) tag)))))
                                  (if good (atomic-fxbox+/fetch! ok-count 1)))))))
                        acc))))))
      (for-each thread-join! threads)
      (test-equal num-threads (atomic-fxbox-ref ok-count)))))

;;;============================================================================

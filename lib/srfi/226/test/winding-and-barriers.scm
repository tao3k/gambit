;;;============================================================================

;;; File: "winding-and-barriers.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;; Winding Before-Thunk Exception Routing & Zero-Leak Guard Gating

(let ()
  ;; 1. Non-composable continuation invoked under a new prompt & catcher:
  ;;    a raising target dynamic-wind before-thunk MUST route to the resumer's
  ;;    catcher, never time-traveling back to the original capture-site catcher.
  (let ((pt (make-continuation-prompt-tag 'wg-nc))
        (saved-k #f)
        (first? #t)
        (orig-hits 0))
    (with-exception-catcher
     (lambda (e) (set! orig-hits (fx+ orig-hits 1)) (list 'orig e))
     (lambda ()
       (call-with-continuation-prompt
        (lambda ()
          (dynamic-wind
            (lambda () (if (not first?) (raise 'before-boom-nc)))
            (lambda ()
              (call-with-non-composable-continuation
               (lambda (k) (set! saved-k k) 'cap)
               pt))
            (lambda () #!void)))
        pt)))
    (set! first? #f)
    (test-equal '(resumer before-boom-nc)
      (with-exception-catcher
       (lambda (e) (list 'resumer e))
       (lambda ()
         (call-with-continuation-prompt
          (lambda () (saved-k 'go))
          pt))))
    (test-equal 0 orig-hits))

  ;; 2. Same routing guarantee for delimited call/1cc!
  (let ((pt (make-continuation-prompt-tag 'wg-1cc))
        (saved-k #f)
        (first? #t)
        (orig-hits 0))
    (with-exception-catcher
     (lambda (e) (set! orig-hits (fx+ orig-hits 1)) (list 'orig e))
     (lambda ()
       (call-with-continuation-prompt
        (lambda ()
          (dynamic-wind
            (lambda () (if (not first?) (raise 'before-boom-1cc)))
            (lambda ()
              (call/1cc (lambda (k) (set! saved-k k) 'cap) pt))
            (lambda () #!void)))
        pt)))
    (set! first? #f)
    (test-equal '(resumer before-boom-1cc)
      (with-exception-catcher
       (lambda (e) (list 'resumer e))
       (lambda ()
         (call-with-continuation-prompt
          (lambda () (saved-k 'go))
          pt))))
    (test-equal 0 orig-hits))

  ;; 3. Caller dynamic-wind after-thunk raising during composable replay whose
  ;;    target has zero before-thunks MUST leak 0 frames onto st.mc.
  (let ((pt (make-continuation-prompt-tag 'wg-leak))
        (saved-k #f))
    (call-with-continuation-prompt
     (lambda ()
       (call-with-composable-continuation
        (lambda (k) (set! saved-k k) 'cap)
        pt))
     pt)
    (let ((mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
      (test-equal 'caller-after-boom
        (with-exception-catcher
         (lambda (e) e)
         (lambda ()
           (dynamic-wind
             (lambda () #!void)
             (lambda () (saved-k 'go))
             (lambda () (raise 'caller-after-boom))))))
      (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))

  ;; 4. Two-phase split winding: caller bare dynamic-wind after-thunk raises
  ;;    while target ALSO has a pending before-thunk -> MUST leak 0 frames onto
  ;;    st.mc (guard frame is installed only after caller unwind completes).
  (let ((pt (make-continuation-prompt-tag 'wg-2phase))
        (saved-k #f))
    (call-with-continuation-prompt
     (lambda ()
       (dynamic-wind
         (lambda () #!void)
         (lambda ()
           (call-with-composable-continuation
            (lambda (k) (set! saved-k k) 'cap)
            pt))
         (lambda () #!void)))
     pt)
    (let ((mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
      (test-equal 'two-sided-after-boom
        (with-exception-catcher
         (lambda (e) e)
         (lambda ()
           (dynamic-wind
             (lambda () #!void)
             (lambda () (saved-k 'go))
             (lambda () (raise 'two-sided-after-boom))))))
      (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))

  ;; 5. Deep sibling dynamic-wind tree: exact LCA unwind/wind ordering and
  ;;    resumer exception routing on nested target before-thunk raise.
  (let ((pt (make-continuation-prompt-tag 'wg-lca))
        (saved-k #f)
        (boom? #f)
        (log '()))
    (call-with-continuation-prompt
     (lambda ()
       (dynamic-wind
         (lambda () (set! log (cons 't1-in log)))
         (lambda ()
           (dynamic-wind
             (lambda ()
               (set! log (cons 't2-in log))
               (if boom? (raise 't2-before-boom)))
             (lambda ()
               (call-with-composable-continuation
                (lambda (k) (set! saved-k k) 'cap)
                pt))
             (lambda () (set! log (cons 't2-out log)))))
         (lambda () (set! log (cons 't1-out log)))))
     pt)
    (set! log '())
    (set! boom? #t)
    (let ((mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
      (test-equal '(resumer t2-before-boom)
        (with-exception-catcher
         (lambda (e) (list 'resumer e))
         (lambda ()
           (dynamic-wind
             (lambda () (set! log (cons 'c1-in log)))
             (lambda () (saved-k 'go))
             (lambda () (set! log (cons 'c1-out log)))))))
      (test-equal '(c1-in c1-out t1-in t2-in t1-out) (reverse log))
      (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))

  ;; 6. Transactional exception unwinding: when an escaping with-exception-catcher
  ;;    outside a prompt catches an exception raised inside dynamic-wind, the
  ;;    inner after-thunk MUST observe live enclosing prompt and marks, and
  ;;    aborting to that prompt inside the after-thunk MUST succeed cleanly.
  (let ((pt (make-continuation-prompt-tag 'tx-unwind-1))
        (seen-mark #f)
        (seen-prompt #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (test-equal '(caught tx-boom)
      (with-exception-catcher
       (lambda (e) (list 'caught e))
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (with-continuation-mark 'tx-k 'live-v
              (dynamic-wind
                (lambda () #!void)
                (lambda () (raise 'tx-boom))
                (lambda ()
                  (set! seen-mark (continuation-mark-set-first (current-continuation-marks) 'tx-k))
                  (set! seen-prompt (continuation-prompt-available? pt))))))
          pt))))
    (test-equal 'live-v seen-mark)
    (test-equal #t seen-prompt)
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  (let ((pt (make-continuation-prompt-tag 'tx-unwind-abort))
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (test-equal 'recovered-in-after
      (with-exception-catcher
       (lambda (e) (list 'unexpected e))
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (dynamic-wind
              (lambda () #!void)
              (lambda () (raise 'tx-boom-abort))
              (lambda () (abort-current-continuation pt 'recovered-in-after))))
          pt
          (lambda (x) x)))))
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  ;; 7. Continuable with-exception-handler outside prompt + inner dynamic-wind:
  ;;    MUST NOT prematurely run after-thunks before returning.
  (let ((pt (make-continuation-prompt-tag 'tx-unwind-cont))
        (after-cnt 0))
    (test-equal '(body (cont sig) 0)
      (with-exception-handler
       (lambda (e) (list 'cont e))
       (lambda ()
         (call-with-continuation-prompt
          (lambda ()
            (dynamic-wind
              (lambda () #!void)
              (lambda () (list 'body (raise 'sig) after-cnt))
              (lambda () (set! after-cnt (fx+ after-cnt 1)))))
          pt))))
    (test-equal 1 after-cnt))

  ;; 8. Bare with-continuation-mark transactional exception unwinding: inner
  ;;    dynamic-wind after-thunks MUST see the enclosing mark (including when
  ;;    the after-thunk itself raises), while outer catchers see it popped.
  (let ((seen1 #f)
        (seen2 #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (test-equal '(boom-mark gone)
      (with-exception-catcher
       (lambda (e)
         (list e (continuation-mark-set-first (current-continuation-marks) 'bare-mk 'gone)))
       (lambda ()
         (with-continuation-mark 'bare-mk 'live-bare-mark
           (dynamic-wind
             (lambda () #!void)
             (lambda () (raise 'boom-mark))
             (lambda ()
               (set! seen1 (continuation-mark-set-first (current-continuation-marks) 'bare-mk))))))))
    (test-equal 'live-bare-mark seen1)
    (test-equal '(boom-in-after gone)
      (with-exception-catcher
       (lambda (e)
         (list e (continuation-mark-set-first (current-continuation-marks) 'bare-mk 'gone)))
       (lambda ()
         (with-continuation-mark 'bare-mk 'live-in-after
           (dynamic-wind
             (lambda () #!void)
             (lambda () (raise 'boom-first))
             (lambda ()
               (set! seen2 (continuation-mark-set-first (current-continuation-marks) 'bare-mk 'missing))
               (raise 'boom-in-after)))))))
    (test-equal 'live-in-after seen2)
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  ;; 9. Bare with-continuation-mark wrapping a prompt under with-exception-catcher:
  ;;    MUST preserve the escaping exception-handler chain so inner dynamic-wind
  ;;    after-thunks observe both the outer mark and the inner prompt live.
  (let ((pt (make-continuation-prompt-tag 'bare-mark-prompt-pt))
        (seen-mark #f)
        (seen-prompt #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (test-equal '(caught mark-prompt-boom gone)
      (with-exception-catcher
       (lambda (e)
         (list 'caught e (continuation-mark-set-first (current-continuation-marks) 'outer-mk 'gone)))
       (lambda ()
         (with-continuation-mark 'outer-mk 'live-outer-mark
           (call-with-continuation-prompt
            (lambda ()
              (dynamic-wind
                (lambda () #!void)
                (lambda () (raise 'mark-prompt-boom))
                (lambda ()
                  (set! seen-mark (continuation-mark-set-first (current-continuation-marks) 'outer-mk))
                  (set! seen-prompt (continuation-prompt-available? pt)))))
            pt)))))
    (test-equal 'live-outer-mark seen-mark)
    (test-equal #t seen-prompt)
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  ;; 10. Native continuation-barrier linearity across composable replays:
  ;;     replaying a composable continuation inside single or nested barriers
  ;;     MUST NOT duplicate barrier tokens or poison post-barrier captures.
  (let ((pt-out (make-continuation-prompt-tag 'bar-lin-out))
        (pt-in  (make-continuation-prompt-tag 'bar-lin-in))
        (saved #f)
        (b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
    (call-with-continuation-prompt
     (lambda ()
       (fx+ 1 (call-with-composable-continuation (lambda (k) (set! saved k) 0) pt-in)))
     pt-in)
    (test-equal 32
      (call-with-continuation-barrier
       (lambda ()
         (call-with-continuation-barrier
          (lambda () (fx+ (saved 10) (saved 20)))))))
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current))))
    (test-equal 77
      (call-with-continuation-prompt
       (lambda ()
         (call-with-continuation-barrier (lambda () (saved 10)))
         (call-with-composable-continuation (lambda (k) (k 77)) pt-out))
       pt-out))
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))

  ;; 11. Target dynamic-wind before-thunk during composable replay inside a
  ;;     continuation barrier MUST observe the barrier live (no capture bypass).
  (let ((pt-out (make-continuation-prompt-tag 'bar-bypass-out))
        (pt-in  (make-continuation-prompt-tag 'bar-bypass-in))
        (saved #f)
        (first-run #t)
        (before-res #f)
        (b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
    (call-with-continuation-prompt
     (lambda ()
       (dynamic-wind
         (lambda ()
           (if (not first-run)
               (set! before-res
                 (with-exception-catcher
                  (lambda (e) 'blocked-ok)
                  (lambda ()
                    (call-with-composable-continuation (lambda (k) 'bypassed) pt-out))))))
         (lambda ()
           (set! first-run #f)
           (call-with-composable-continuation (lambda (k) (set! saved k) 'init) pt-in))
         (lambda () #!void)))
     pt-in)
    (call-with-continuation-prompt
     (lambda ()
       (call-with-continuation-barrier
        (lambda () (saved 'go))))
     pt-out)
    (test-equal 'blocked-ok before-res)
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))

  ;; 12. Exception raised inside a composable continuation replayed inside a
  ;;     continuation barrier: caught outside leaves 0 leaked barriers; caught
  ;;     inside preserves exact barrier count 1 inside and 0 after exit.
  (let ((pt (make-continuation-prompt-tag 'bar-exc-pt))
        (saved #f)
        (in-k-b #f)
        (b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
    (call-with-continuation-prompt
     (lambda ()
       (dynamic-wind
         (lambda () #!void)
         (lambda () ((call-with-composable-continuation (lambda (k) (set! saved k) (lambda () 0)) pt)))
         (lambda () #!void)))
     pt)
    (test-equal '(caught bar-out-boom 0)
      (with-exception-catcher
       (lambda (e) (list 'caught e (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
       (lambda ()
         (call-with-continuation-barrier
          (lambda ()
            (saved (lambda ()
                     (set! in-k-b (length (srfi/226#%tc-barriers (srfi/226#%tc-current))))
                     (raise 'bar-out-boom))))))))
    (test-equal (fx+ b-before 1) in-k-b)
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current))))
    (test-equal (list 'caught-in 'bar-in-boom (fx+ b-before 1))
      (call-with-continuation-barrier
       (lambda ()
         (with-exception-catcher
          (lambda (e) (list 'caught-in e (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
          (lambda () (saved (lambda () (raise 'bar-in-boom))))))))
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))

  ;; 13. Bare continuation barrier wrapping a prompt preserves escaping handler
  ;;     chain, inner dynamic-wind visibility, and 0/N multiple return values.
  (let ((pt (make-continuation-prompt-tag 'bar-wrap-pt))
        (seen-prompt #f)
        (seen-b #f)
        (b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
    (test-equal '(caught bar-wrap-boom 0)
      (with-exception-catcher
       (lambda (e) (list 'caught e (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))
       (lambda ()
         (call-with-continuation-barrier
          (lambda ()
            (call-with-continuation-prompt
             (lambda ()
               (dynamic-wind
                 (lambda () #!void)
                 (lambda () (raise 'bar-wrap-boom))
                 (lambda ()
                   (set! seen-prompt (continuation-prompt-available? pt))
                   (set! seen-b (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))))
             pt))))))
    (test-equal #t seen-prompt)
    (test-equal (fx+ b-before 1) seen-b)
    (test-equal '() (call-with-values (lambda () (call-with-continuation-barrier (lambda () (values)))) list))
    (test-equal '(1 2 3) (call-with-values (lambda () (call-with-continuation-barrier (lambda () (values 1 2 3)))) list))
    (test-equal b-before (length (srfi/226#%tc-barriers (srfi/226#%tc-current)))))

  ;; 14. call-in-continuation across composable, non-composable, atomic one-shot,
  ;;     and promoted multi-shot continuations: executes thunk in target extent,
  ;;     preserves pre-CAS one-shot validation, multiple values, and winding guards.
  (let ((pt (make-continuation-prompt-tag 'cic-comp-pt))
        (saved #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (call-with-continuation-prompt
     (lambda ()
       (with-continuation-mark 'cic-mk 'in-k
         (with-exception-catcher
          (lambda (e) (list 'caught-in-k e (continuation-mark-set-first (current-continuation-marks) 'cic-mk)))
          (lambda ()
            (call-with-values
             (lambda () (call-with-composable-continuation (lambda (k) (set! saved k) (values 0 0)) pt))
             (lambda (a b) (fx+ a b)))))))
     pt)
    (test-equal 42
      (call-in-continuation
       saved
       (lambda ()
         (if (eq? (continuation-mark-set-first (current-continuation-marks) 'cic-mk) 'in-k)
             (values 12 30)
             (values -1 -1)))))
    (test-equal '(caught-in-k cic-boom in-k)
      (call-in-continuation saved (lambda () (raise 'cic-boom))))
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))

  (let ((pt (make-continuation-prompt-tag 'cic-1cc-pt))
        (saved #f)
        (mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current)))))
    (call-with-continuation-prompt
     (lambda ()
       (let ((v (call/1cc (lambda (k) (set! saved k) 'cap) pt)))
         (if (eq? v 'cap) 'init (list 'got v))))
     pt)
    ;; Rejected call-in-continuation (missing target prompt) MUST NOT burn live one-shot k.
    (test-equal #t
      (with-exception-catcher (lambda (e) #t)
                              (lambda () (call-in-continuation saved (lambda () 1)) #f)))
    (test-equal #f (one-shot-continuation-consumed? saved))
    (test-equal '(got 77)
      (call-with-continuation-prompt
       (lambda () (call-in-continuation saved (lambda () 77)))
       pt))
    (test-equal #t (one-shot-continuation-consumed? saved))
    (test-equal #t
      (with-exception-catcher (lambda (e) #t)
                              (lambda ()
                                (call-with-continuation-prompt
                                 (lambda () (call-in-continuation saved (lambda () 88)))
                                 pt)
                                #f)))
    (test-equal mc-before (length (srfi/226#%tc-mc (srfi/226#%tc-current))))))

;;;============================================================================

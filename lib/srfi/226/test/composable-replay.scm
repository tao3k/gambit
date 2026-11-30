;;;============================================================================

;;; File: "composable-replay.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;; Transactional Composable Continuation Replay Across dynamic-wind & Barriers

;; Caller dynamic-wind after-thunk must observe pure caller prompts and marks
;; (never the target composable continuation's not-yet-entered prompts or marks).
(let ((t-out (make-continuation-prompt-tag 'comp-dw-out))
      (t-in (make-continuation-prompt-tag 'comp-dw-in))
      (saved #f)
      (log '()))
  (call-with-continuation-prompt
   (lambda ()
     (call-with-continuation-prompt
      (lambda ()
        (with-continuation-mark 'mk 'target-mark
          (+ 1 (call-with-composable-continuation (lambda (k) (set! saved k) 0) t-out))))
      t-in))
   t-out)
  (let ((res
         (call-with-continuation-prompt
          (lambda ()
            (with-continuation-mark 'mk 'caller-mark
              (dynamic-wind
                (lambda ()
                  (set! log (cons (list 'before
                                        (continuation-prompt-available? t-in)
                                        (continuation-mark-set->list
                                         (current-continuation-marks) 'mk))
                                  log)))
                (lambda () (saved 10))
                (lambda ()
                  (set! log (cons (list 'after
                                        (continuation-prompt-available? t-in)
                                        (continuation-mark-set->list
                                         (current-continuation-marks) 'mk))
                                  log))))))
          t-out)))
    (test-equal 11 res)
    (test-equal '((before #f (caller-mark))
                  (after #f (caller-mark))
                  (before #f (caller-mark))
                  (after #f (caller-mark)))
                (reverse log))))

;; Continuation barrier remains strictly enforced when invoking a multi-shot or
;; one-shot composable continuation captured outside the barrier.
(let ((t-outer (make-continuation-prompt-tag 'bar-outer))
      (t-cap (make-continuation-prompt-tag 'bar-cap))
      (saved-multi #f)
      (saved-1shot #f))
  (call-with-continuation-prompt
   (lambda ()
     (let ((v (call-with-composable-continuation (lambda (k) (set! saved-multi k) 'init) t-cap)))
       (if (eq? v 'go)
           (call-with-composable-continuation (lambda (k) 'barrier-bypassed) t-outer)
           v)))
   t-cap)
  (call-with-continuation-prompt
   (lambda ()
     (let ((v (call-with-one-shot-composable-continuation (lambda (k) (set! saved-1shot k) 'init) t-cap)))
       (if (eq? v 'go)
           (call-with-composable-continuation (lambda (k) 'barrier-bypassed) t-outer)
           v)))
   t-cap)
  (test-equal 'barrier-enforced
    (call-with-continuation-prompt
     (lambda ()
       (call-with-continuation-barrier
        (lambda ()
          (with-exception-catcher
           (lambda (e) 'barrier-enforced)
           (lambda () (saved-multi 'go))))))
     t-outer))
  (test-equal 'barrier-enforced
    (call-with-continuation-prompt
     (lambda ()
       (call-with-continuation-barrier
        (lambda ()
          (with-exception-catcher
           (lambda (e) 'barrier-enforced)
           (lambda () (saved-1shot 'go))))))
     t-outer)))

;; Multi-value composable continuation across caller dynamic-wind and barrier.
(let ((t-mv (make-continuation-prompt-tag 'comp-mv))
      (saved-mv #f)
      (after-saw #f))
  (call-with-continuation-prompt
   (lambda ()
     (with-continuation-mark 'mvk 'target-mv
       (call-with-values
         (lambda ()
           (call-with-composable-continuation (lambda (k) (set! saved-mv k) (values 0 0)) t-mv))
         (lambda (a b) (+ a b)))))
   t-mv)
  (test-equal 30
    (call-with-continuation-prompt
     (lambda ()
       (with-continuation-mark 'mvk 'caller-mv
         (dynamic-wind
           (lambda () #!void)
           (lambda () (saved-mv 10 20))
           (lambda ()
             (if (not after-saw)
                 (set! after-saw (continuation-mark-set->list (current-continuation-marks) 'mvk)))))))
     t-mv))
  (test-equal '(caller-mv) after-saw))

;; Adaptive-P SMP torture: concurrent composable replay across dynamic-wind and
;; continuation barriers interleaved with GC.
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
                          (let ((tg-out (make-continuation-prompt-tag 'smp-cb-out))
                                (tg-cap (make-continuation-prompt-tag 'smp-cb-cap)))
                            (let rloop ((r 0) (good #t))
                              (if (fx< r rounds)
                                  (let ((sk #f) (after-clean #t))
                                    (call-with-continuation-prompt
                                     (lambda ()
                                       (with-continuation-mark 'smk 'target
                                         (let ((v (call-with-composable-continuation
                                                   (lambda (k) (set! sk k) 'init)
                                                   tg-cap)))
                                           (if (eq? v 'probe-barrier)
                                               (call-with-composable-continuation
                                                (lambda (k) 'bypassed)
                                                tg-out)
                                               v))))
                                     tg-cap)
                                    (let ((r1
                                           (call-with-continuation-prompt
                                            (lambda ()
                                              (with-continuation-mark 'smk 'caller
                                                (dynamic-wind
                                                  (lambda () #!void)
                                                  (lambda () (sk r))
                                                  (lambda ()
                                                    (if (not (equal? (continuation-mark-set->list
                                                                      (current-continuation-marks) 'smk)
                                                                     '(caller)))
                                                        (set! after-clean #f))))))
                                            tg-out))
                                          (r2
                                           (call-with-continuation-prompt
                                            (lambda ()
                                              (call-with-continuation-barrier
                                               (lambda ()
                                                 (with-exception-catcher
                                                  (lambda (e) 'blocked)
                                                  (lambda () (sk 'probe-barrier))))))
                                            tg-out)))
                                      (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                      (rloop (fx+ r 1)
                                             (and good after-clean (fx= r1 r) (eq? r2 'blocked)))))
                                  (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                      acc))))))
    (for-each thread-join! threads)
    (test-equal num-threads (atomic-fxbox-ref ok-count))))

;; Aliased one-shot stack-span safety:
;; 1) Direct invocation of a one-shot composable continuation without aborting
;;    first places caller-k above sub-k on the same break chain; repeated
;;    invocations must not corrupt stack grants.
;; 2) Nested raw call/1cc capturing k2 inside k1's receiver, escaping via k1,
;;    and later resuming k2 must preserve k1's underlying stack span for k2.
(let ((t-direct (make-continuation-prompt-tag 'direct-1shot)))
  (let loop ((i 0) (acc 0))
    (if (fx< i 5000)
        (loop (fx+ i 1)
              (fx+ acc
                   (call-with-continuation-prompt
                    (lambda ()
                      (fx+ 1 (call-with-one-shot-composable-continuation
                              (lambda (k) (k 1))
                              t-direct)))
                    t-direct)))
        (test-equal 15000 acc))))

(let loop ((i 0) (ok #t))
  (if (and ok (fx< i 5000))
      (let ((saved-k2 #f))
        (let ((res
               (let ((x (call/1cc
                         (lambda (k1)
                           (let ((y (call/1cc
                                     (lambda (k2)
                                       (set! saved-k2 k2)
                                       (k1 'first-escape)))))
                             (list 'from-k2 y))))))
                 (if (eq? x 'first-escape)
                     (saved-k2 i)
                     x))))
          (loop (fx+ i 1) (equal? res (list 'from-k2 i)))))
      (test-equal #t ok)))

;; Dynamic continuation-barrier push/pop: entering and exiting an inner barrier
;; inside a replayed composable continuation must preserve an enclosing outer barrier.
(let ((t-out (make-continuation-prompt-tag 'dynbar-out))
      (t-cap (make-continuation-prompt-tag 'dynbar-cap))
      (saved #f))
  (call-with-continuation-prompt
   (lambda ()
     (let ((v (call-with-composable-continuation (lambda (k) (set! saved k) 'init) t-cap)))
       (if (eq? v 'go)
           (begin
             (call-with-continuation-barrier (lambda () 'inner-barrier-ok))
             (call-with-composable-continuation (lambda (k) 'outer-barrier-bypassed) t-out))
           v)))
   t-cap)
  (test-equal 'outer-barrier-preserved
    (call-with-continuation-prompt
     (lambda ()
       (call-with-continuation-barrier
        (lambda ()
          (with-exception-catcher
           (lambda (e) 'outer-barrier-preserved)
           (lambda () (saved 'go))))))
     t-out)))

;; Dynamic continuation-mark exception unwind across same-thread and cross-thread
;; composable continuation replay (including tail-position mark replacement).
(let ((tag (make-continuation-prompt-tag 'dynmark-same))
      (saved-k #f))
  (with-continuation-mark 'outer 'dead
    (call-with-continuation-prompt
     (lambda ()
       (with-exception-catcher
        (lambda (e)
          (list 'caught
                (continuation-mark-set->list (current-continuation-marks) 'resumer)
                (continuation-mark-set->list (current-continuation-marks) 'outer)
                (continuation-mark-set->list (current-continuation-marks) 'inner)))
        (lambda ()
          (with-continuation-mark 'inner 'v1
            (with-continuation-mark 'inner 'v2
              (let ((x (call-with-composable-continuation
                        (lambda (k)
                          (set! saved-k k)
                          (abort-current-continuation tag 'cap))
                        tag)))
                (if (eq? x 'boom) (raise 'kaboom) x)))))))
     tag
     (lambda (v) v)))
  (test-equal '() (continuation-mark-set->list (current-continuation-marks) 'outer))
  (with-continuation-mark 'resumer 'alive
    (let ((r (saved-k 'boom)))
      (test-equal '(caught (alive) () ()) r)))
  ;; Non-escaping exception handler returns into active inner mark and exits cleanly.
  (let ((tag2 (make-continuation-prompt-tag 'dynmark-nonesc))
        (saved-k2 #f))
    (call-with-continuation-prompt
     (lambda ()
       (with-exception-handler
        (lambda (e)
          (list 'handled
                (continuation-mark-set->list (current-continuation-marks) 'resumer)
                (continuation-mark-set->list (current-continuation-marks) 'inner)))
        (lambda ()
          (with-continuation-mark 'inner 'in-val
            (let ((x (call-with-composable-continuation
                      (lambda (k)
                        (set! saved-k2 k)
                        (abort-current-continuation tag2 'cap))
                      tag2)))
              (let ((hr (if (eq? x 'go) (raise 'soft) x)))
                (list hr (continuation-mark-set->list (current-continuation-marks) 'inner))))))))
     tag2
     (lambda (v) v))
    (with-continuation-mark 'resumer 'alive2
      (test-equal '((handled (alive2) ()) (in-val)) (saved-k2 'go)))))

;; Cross-thread SMP replay of with-continuation-mark exception unwind:
;; invoking threads must unwind only their own mark stacks without touching the
;; capture thread's mark stack.
(let* ((hw (##current-vm-processor-count))
       (num-threads (max 2 (min 8 hw)))
       (rounds 40)
       (tag (make-continuation-prompt-tag 'dynmark-smp))
       (saved-k #f)
       (ok-count (make-atomic-fxbox 0)))
  (with-continuation-mark 'origin-dead 'corrupt
    (call-with-continuation-prompt
     (lambda ()
       (with-exception-catcher
        (lambda (e)
          (list (continuation-mark-set->list (current-continuation-marks) 'worker-mark)
                (continuation-mark-set->list (current-continuation-marks) 'origin-dead)
                (continuation-mark-set->list (current-continuation-marks) 'inner)))
        (lambda ()
          (with-continuation-mark 'inner 'v1
            (with-continuation-mark 'inner 'v2
              (let ((x (call-with-composable-continuation
                        (lambda (k)
                          (set! saved-k k)
                          (abort-current-continuation tag 'cap))
                        tag)))
                (if (eq? x 'boom) (raise 'smp-err) x)))))))
     tag
     (lambda (v) v)))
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
                                (let ((res
                                       (with-continuation-mark 'worker-mark t
                                         (saved-k 'boom))))
                                  (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                  (rloop (fx+ r 1)
                                         (and good
                                              (equal? res (list (list t) '() '()))
                                              (null? (continuation-mark-set->list
                                                      (current-continuation-marks) 'inner))
                                              (null? (continuation-mark-set->list
                                                      (current-continuation-marks) 'worker-mark)))))
                                (if good (atomic-fxbox+/fetch! ok-count 1)))))))
                      acc))))))
    (for-each thread-join! threads)
    (test-equal num-threads (atomic-fxbox-ref ok-count))
    (test-equal '() (continuation-mark-set->list (current-continuation-marks) 'origin-dead))
    (test-equal '() (continuation-mark-set->list (current-continuation-marks) 'inner))))

;; Tail-checked call-with-immediate-continuation-mark:
;; tail position observes the immediate mark (including chained tail marks and
;; tail helper calls); non-tail, cross-prompt, and outer-only frames see default.
(let ((tail-helper
       (lambda (k d) (call-with-immediate-continuation-mark k (lambda (v) v) d))))
  (test-equal 42
    (with-continuation-mark 'imm 42
      (call-with-immediate-continuation-mark 'imm (lambda (v) v) 'none)))
  (test-equal 42
    (with-continuation-mark 'imm 42
      (call-with-immediate-continuation-mark 'imm (lambda (v) v))))
  (test-equal 99
    (with-continuation-mark 'imm 42
      (with-continuation-mark 'other 'x
        (with-continuation-mark 'imm 99
          (tail-helper 'imm 'none)))))
  (test-equal 'x
    (with-continuation-mark 'imm 42
      (with-continuation-mark 'other 'x
        (tail-helper 'other 'none))))
  (test-equal '(none)
    (with-continuation-mark 'imm 42
      (list (call-with-immediate-continuation-mark 'imm (lambda (v) v) 'none))))
  (test-equal '(#f)
    (with-continuation-mark 'imm 42
      (list (call-with-immediate-continuation-mark 'imm (lambda (v) v)))))
  (test-equal 'none
    (with-continuation-mark 'imm 42
      (call-with-continuation-prompt
       (lambda ()
         (call-with-immediate-continuation-mark 'imm (lambda (v) v) 'none)))))
  (test-equal 'none
    (with-continuation-mark 'imm 42
      (let ((x (with-continuation-mark 'other 1
                 (call-with-immediate-continuation-mark 'imm (lambda (v) v) 'none))))
        x))))

;; Prompt-scoped continuation-marks slicing on captured continuations (including
;; nested self-replay) and strict argument validation.
(let ((t1 (make-continuation-prompt-tag 'cm-t1))
      (t2 (make-continuation-prompt-tag 'cm-t2))
      (saved-comp #f)
      (saved-raw #f))
  (call-with-continuation-prompt
   (lambda ()
     (with-continuation-mark 'm 'outer
       (call-with-continuation-prompt
        (lambda ()
          (with-continuation-mark 'm 'inner
            (call-with-composable-continuation
             (lambda (k)
               (set! saved-comp k)
               (abort-current-continuation t1 'done))
             t1)))
        t2
        (lambda (v) v))))
   t1
   (lambda (v) v))
  (test-equal '(inner outer) (continuation-mark-set->list (continuation-marks saved-comp t1) 'm))
  (test-equal '(inner) (continuation-mark-set->list (continuation-marks saved-comp t2) 'm))
  ;; Raw call/1cc captured across nested prompt t2:
  (with-continuation-mark 'rm 'outer
    (call-with-continuation-prompt
     (lambda ()
       (with-continuation-mark 'rm 'inner
         (call/1cc (lambda (k) (set! saved-raw k) 'ok) t1)))
     t2
     (lambda (v) v)))
  (test-equal '(inner) (continuation-mark-set->list (continuation-marks saved-raw t2) 'rm))
  ;; Nested self-replay: replay inner continuation inside t2 and capture again up to t1.
  (let ((t-rep (make-continuation-prompt-tag 'cm-rep))
        (t-mid (make-continuation-prompt-tag 'cm-mid))
        (k-once #f)
        (k-twice #f))
    (call-with-continuation-prompt
     (lambda ()
       (with-continuation-mark 'rep 'a
         (let ((x (call-with-composable-continuation
                   (lambda (k)
                     (set! k-once k)
                     (abort-current-continuation t-rep 'c1))
                   t-rep)))
           (if (eq? x 'capture-again)
               (call-with-composable-continuation
                (lambda (k)
                  (set! k-twice k)
                  (abort-current-continuation t-rep 'c2))
                t-rep)
               x))))
     t-rep
     (lambda (v) v))
    (call-with-continuation-prompt
     (lambda ()
       (with-continuation-mark 'rep 'a
         (call-with-continuation-prompt
          (lambda () (k-once 'capture-again))
          t-mid
          (lambda (v) v))))
     t-rep
     (lambda (v) v))
    (test-equal '(a a) (continuation-mark-set->list (continuation-marks k-twice t-rep) 'rep))
    (test-equal '(a) (continuation-mark-set->list (continuation-marks k-twice t-mid) 'rep)))
  ;; Invalid non-continuation argument rejection:
  (let ((check-err (lambda (th)
                     (with-exception-catcher (lambda (e) #t) (lambda () (th) #f)))))
    (test-equal #t (check-err (lambda () (continuation-marks 123))))
    (test-equal #t (check-err (lambda () (continuation-mark-set->list 'bad 'm))))
    (test-equal #t (check-err (lambda () (continuation-mark-set->list* 42 '(m)))))
    (test-equal #t (check-err (lambda () (continuation-mark-set-first "bad" 'm))))))

;; Prompt-scoped barrier capture/restore for non-composable continuations and
;; prompted call/1cc:
;; 1) Invoking a barrier-free non-composable continuation or prompted call/1cc
;;    inside an enclosing outer barrier must preserve that outer barrier.
;; 2) Capturing a non-composable continuation or prompted call/1cc inside an
;;    outer barrier that lies outside the delimiting prompt must NOT suffer a
;;    false-positive barrier error when invoked in a fresh prompt outside that
;;    outer barrier.
;; 3) Capturing across an inner barrier inside the delimiting prompt must block
;;    invocation from outside that inner barrier while permitting invocation
;;    within the same inner barrier.
(let ((t-out (make-continuation-prompt-tag 'ncb-out))
      (t-in  (make-continuation-prompt-tag 'ncb-in))
      (saved-nc #f)
      (saved-1cc #f))
  (call-with-continuation-prompt
   (lambda ()
     (let ((v (call-with-non-composable-continuation
               (lambda (k) (set! saved-nc k) 'cap)
               t-in)))
       (if (eq? v 'probe)
           (call-with-composable-continuation (lambda (k) 'bypassed) t-out)
           v)))
   t-in)
  (call-with-continuation-prompt
   (lambda ()
     (let ((v (call/1cc (lambda (k) (set! saved-1cc k) 'cap) t-in)))
       (if (eq? v 'probe)
           (call-with-composable-continuation (lambda (k) 'bypassed) t-out)
           v)))
   t-in)
  (test-equal 'blocked-nc
    (call-with-continuation-prompt
     (lambda ()
       (call-with-continuation-barrier
        (lambda ()
          (with-exception-catcher
           (lambda (e) 'blocked-nc)
           (lambda ()
             (call-with-continuation-prompt
              (lambda () (saved-nc 'probe))
              t-in))))))
     t-out))
  (test-equal 'blocked-1cc
    (call-with-continuation-prompt
     (lambda ()
       (call-with-continuation-barrier
        (lambda ()
          (with-exception-catcher
           (lambda (e) 'blocked-1cc)
           (lambda ()
             (call-with-continuation-prompt
              (lambda () (saved-1cc 'probe))
              t-in))))))
     t-out)))

(let ((t-in (make-continuation-prompt-tag 'ncb-nofp))
      (saved-nc #f)
      (saved-1cc #f))
  (call-with-continuation-barrier
   (lambda ()
     (call-with-continuation-prompt
      (lambda ()
        (let ((v (call-with-non-composable-continuation
                  (lambda (k) (set! saved-nc k) 'cap)
                  t-in)))
          (if (number? v) (fx+ v 10) v)))
      t-in)
     (call-with-continuation-prompt
      (lambda ()
        (let ((v (call/1cc (lambda (k) (set! saved-1cc k) 'cap) t-in)))
          (if (number? v) (fx+ v 20) v)))
      t-in)))
  (test-equal 42 (call-with-continuation-prompt (lambda () (saved-nc 32)) t-in))
  (test-equal 52 (call-with-continuation-prompt (lambda () (saved-1cc 32)) t-in)))

(let ((t-in (make-continuation-prompt-tag 'ncb-inner))
      (saved-inner #f)
      (in-same-res #f))
  (call-with-continuation-prompt
   (lambda ()
     (call-with-continuation-barrier
      (lambda ()
        (let ((v (call-with-non-composable-continuation
                  (lambda (k) (set! saved-inner k) 'first)
                  t-in)))
          (if (eq? v 'first)
              (saved-inner 'same-barrier-ok)
              (set! in-same-res v))))))
   t-in)
  (test-equal 'same-barrier-ok in-same-res)
  (test-equal 'inner-blocked
    (call-with-continuation-prompt
     (lambda ()
       (with-exception-catcher
        (lambda (e) 'inner-blocked)
        (lambda () (saved-inner 'illegal-entry))))
     t-in)))

;; Optional continuation argument on continuation-prompt-available?
(let ((t1 (make-continuation-prompt-tag 'cpa-t1))
      (t2 (make-continuation-prompt-tag 'cpa-t2))
      (t3 (make-continuation-prompt-tag 'cpa-t3))
      (k-comp #f)
      (k-1shot #f)
      (k-raw #f))
  (call-with-continuation-prompt
   (lambda ()
     (call-with-continuation-prompt
      (lambda ()
        (call-with-composable-continuation (lambda (k) (set! k-comp k) 'ok) t1)
        (call-with-one-shot-composable-continuation (lambda (k) (set! k-1shot k) 'ok) t1)
        (call/1cc (lambda (k) (set! k-raw k) 'ok) t3))
      t2))
   t1)
  (test-equal #t (continuation-prompt-available? t2 k-comp))
  (test-equal #f (continuation-prompt-available? t1 k-comp))
  (test-equal #f (continuation-prompt-available? t3 k-comp))
  (test-equal #t (continuation-prompt-available? t2 k-1shot))
  (test-equal #t (continuation-prompt-available? t2 k-raw))
  (test-equal #t (continuation-prompt-available? t1 k-raw))
  (test-equal #f (continuation-prompt-available? t3 k-raw))
  ;; Consumed one-shot continuation returns #f cleanly
  (k-1shot 'consume)
  (test-equal #f (continuation-prompt-available? t2 k-1shot))
  ;; Invalid continuation argument raises
  (test-equal #t
    (with-exception-catcher
     (lambda (e) #t)
     (lambda () (continuation-prompt-available? t1 'not-a-cont) #f))))

;; Adaptive-P SMP torture: concurrent non-composable barrier preservation +
;; false-positive absence + dynamic-wind unwind + ##gc across P threads.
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
                          (let ((tg-out (make-continuation-prompt-tag 'smp-ncb-out))
                                (tg-in  (make-continuation-prompt-tag 'smp-ncb-in)))
                            (let rloop ((r 0) (good #t))
                              (if (fx< r rounds)
                                  (let ((sk #f))
                                    (call-with-continuation-barrier
                                     (lambda ()
                                       (call-with-continuation-prompt
                                        (lambda ()
                                          (let ((v (call-with-non-composable-continuation
                                                    (lambda (k) (set! sk k) 'init)
                                                    tg-in)))
                                            (if (eq? v 'probe)
                                                (call-with-composable-continuation
                                                 (lambda (k) 'bypassed)
                                                 tg-out)
                                                v)))
                                        tg-in)))
                                    (let ((r1 (call-with-continuation-prompt
                                               (lambda () (sk r))
                                               tg-in))
                                          (r2 (call-with-continuation-prompt
                                               (lambda ()
                                                 (call-with-continuation-barrier
                                                  (lambda ()
                                                    (with-exception-catcher
                                                     (lambda (e) 'blocked)
                                                     (lambda ()
                                                       (call-with-continuation-prompt
                                                        (lambda () (sk 'probe))
                                                        tg-in))))))
                                               tg-out)))
                                      (if (and (fx= t 0) (fx= (fxand r 7) 7)) (##gc))
                                      (rloop (fx+ r 1)
                                             (and good (fx= r1 r) (eq? r2 'blocked)))))
                                  (if good (atomic-fxbox+/fetch! ok-count 1))))))))
                      acc))))))
    (for-each thread-join! threads)
    (test-equal num-threads (atomic-fxbox-ref ok-count))))

;; Delimited dynamic environment (parameterization) rebasing across
;; composable, one-shot, non-composable, nested prompt, port, and SMP replays.
(let ()
  ;; Parameterization outside a prompt is excluded from composable continuations
  (let ((p (make-parameter 1))
        (c #f))
    (parameterize ((p 2))
      (call-with-continuation-prompt
       (lambda ()
         (call-with-composable-continuation (lambda (k) (set! c k)))
         (p))))
    (test-equal '(1 3)
      (list (c) (parameterize ((p 3)) (c)))))

  ;; One-shot composable continuation
  (let ((p (make-parameter 1))
        (c1 #f)
        (c2 #f))
    (parameterize ((p 2))
      (call-with-continuation-prompt
       (lambda ()
         (call-with-one-shot-composable-continuation (lambda (k) (set! c1 k)))
         (p))))
    (parameterize ((p 2))
      (call-with-continuation-prompt
       (lambda ()
         (call-with-one-shot-composable-continuation (lambda (k) (set! c2 k)))
         (p))))
    (test-equal '(1 3)
      (list (c1) (parameterize ((p 3)) (c2)))))

  ;; `call-in-continuation` with composable continuation under distinct parameterizations
  (let ((p (make-parameter 1))
        (c #f))
    (parameterize ((p 2))
      (call-with-continuation-prompt
       (lambda ()
         (+ (call-with-composable-continuation (lambda (k) (set! c k) 0))
            (p)))))
    (test-equal '(11 33)
      (list (call-in-continuation c * 2 5)
            (parameterize ((p 3)) (call-in-continuation c * 3 10)))))

  ;; Inner parameterizations are preserved while outer parameterizations are excluded
  (let ((p (make-parameter 1))
        (q (make-parameter 10))
        (c #f))
    (parameterize ((p 2))
      (call-with-continuation-prompt
       (lambda ()
         (parameterize ((q 20))
           (call-with-composable-continuation (lambda (k) (set! c k)))
           (list (p) (q))))))
    (test-equal '((1 20) (3 20))
      (list (c) (parameterize ((p 3)) (c)))))

  ;; Inner parameterization shadowing the same parameter overrides caller binding
  (let ((p (make-parameter 1))
        (c #f))
    (parameterize ((p 2))
      (call-with-continuation-prompt
       (lambda ()
         (parameterize ((p 20))
           (call-with-composable-continuation (lambda (k) (set! c k)))
           (p)))))
    (test-equal '(20 20)
      (list (c) (parameterize ((p 3)) (c)))))

  ;; Nested inner prompt frames rebase their return continuations onto resumer parameterization
  (let ((t-out (make-continuation-prompt-tag 'pdelim-out))
        (t-in  (make-continuation-prompt-tag 'pdelim-in))
        (p (make-parameter 1))
        (q (make-parameter 10))
        (c1 #f)
        (c2 #f))
    (parameterize ((p 2))
      (call-with-continuation-prompt
       (lambda ()
         (let ((v (call-with-continuation-prompt
                   (lambda ()
                     (call-with-composable-continuation (lambda (k) (set! c1 k)) t-out)
                     (p))
                   t-in)))
           (list v (p))))
       t-out))
    (test-equal '((1 1) (3 3))
      (list (c1) (parameterize ((p 3)) (c1))))
    (parameterize ((p 2))
      (call-with-continuation-prompt
       (lambda ()
         (parameterize ((q 20))
           (let ((v (call-with-continuation-prompt
                     (lambda ()
                       (call-with-composable-continuation (lambda (k) (set! c2 k)) t-out)
                       (list (p) (q)))
                     t-in)))
             (list v (list (p) (q))))))
       t-out))
    (test-equal '(((1 20) (1 20)) ((3 20) (3 20)))
      (list (c2) (parameterize ((p 3)) (c2)))))

  ;; Non-composable continuations rebase onto the active target prompt's parameterization
  (let ((tag (make-continuation-prompt-tag 'pdelim-noncomp))
        (p (make-parameter 1))
        (kn #f)
        (k1 #f))
    (parameterize ((p 2))
      (call-with-continuation-prompt
       (lambda ()
         (call-with-non-composable-continuation (lambda (k) (set! kn k)) tag)
         (p))
       tag))
    (parameterize ((p 2))
      (call-with-continuation-prompt
       (lambda ()
         (call/1cc (lambda (k) (set! k1 k)) tag)
         (p))
       tag))
    (test-equal '(3 4)
      (list (parameterize ((p 3))
              (call-with-continuation-prompt (lambda () (kn)) tag))
            (parameterize ((p 4))
              (call-with-continuation-prompt (lambda () (k1)) tag)))))

  ;; Built-in port parameters follow prompt delimiting
  (let ((c #f)
        (sp-outer (open-output-string))
        (sp-call  (open-output-string)))
    (parameterize ((current-output-port sp-outer))
      (call-with-continuation-prompt
       (lambda ()
         (call-with-composable-continuation (lambda (k) (set! c k)))
         (display "hi"))))
    (parameterize ((current-output-port sp-call))
      (c))
    (test-equal "hi" (get-output-string sp-outer))
    (test-equal "hi" (get-output-string sp-call)))

  ;; Multi-core SMP concurrent parameterization rebasing under GC
  (let* ((p (make-parameter 0))
         (q (make-parameter 100))
         (c #f)
         (nthreads (max 4 (##current-vm-processor-count)))
         (iters 40))
    (parameterize ((p -999))
      (call-with-continuation-prompt
       (lambda ()
         (parameterize ((q 200))
           (call-with-composable-continuation (lambda (k) (set! c k)))
           (cons (p) (q))))))
    (let ((threads
           (let loop ((i 0) (acc '()))
             (if (fx= i nthreads)
                 acc
                 (let* ((tid (fx+ i 1))
                        (th (make-thread
                             (lambda ()
                               (let iloop ((j 0) (ok? #t))
                                 (if (fx= j iters)
                                     ok?
                                     (let ((val (parameterize ((p (fx+ (fx* tid 1000) j)))
                                                  (if (fx= (fxmodulo j 13) 0) (##gc))
                                                  (c))))
                                       (iloop (fx+ j 1)
                                              (and ok?
                                                   (equal? val (cons (fx+ (fx* tid 1000) j) 200)))))))))))
                   (thread-start! th)
                   (loop (fx+ i 1) (cons th acc)))))))
      (for-each (lambda (th) (test-equal #t (thread-join! th))) threads))))

;;;============================================================================

;;;============================================================================

;;;============================================================================

;;; File: "shadow-stack-gc.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Dedicated verification suite for the SRFI-226 Mutable Shadow Frame-Slot
;;; Stack (`slots[0..win_sp-1]` + immutable `mc_tail`), Mount-Boundary Eager
;;; Blackening, Suspend-Dirtying Generational Remembered Set, Half-Window
;;; Hysteresis (`CAP=16, HALF=8`), Destructive Window-Slice Abort, Non-Destructive
;;; `call/comp` Full-Window Freeze, and In-Place One-Shot Prompt Reclaim.

;; S1. Strict 0 B prompt push/pop allocation contract & zero zombie retention
(let ((tag (make-continuation-prompt-tag 's1-zero-alloc)))
  ;; Warm up %tc-state & promote both %tc-state and win-slots to mature gen.
  (call-with-continuation-prompt (lambda () 42) tag)
  (##gc)
  (##gc)
  (let* ((st (srfi/226#%tc-current))
         (slots (srfi/226#%tc-win-slots st)))
    (test-equal 0 (srfi/226#%tc-win-sp st))
    ;; Verify every slot in win-slots is strictly #f before hot loop
    (let check0 ((i 0))
      (if (fx< i (vector-length slots))
          (begin (test-equal #f (vector-ref slots i)) (check0 (fx+ i 1)))))
    ;; Run 20,000 nested prompt push/pops + prompt-available? scans inside
    ;; an outer prompt (unscoped hot path): must trigger 0 GCs and leave
    ;; win-sp == 0 with zero zombie references.
    (call-with-continuation-prompt
     (lambda ()
       (let* ((s0 (##process-statistics))
              (gc0 (inexact->exact (round (f64vector-ref s0 6))))
              (sum (let lp ((i 0) (acc 0))
                     (if (fx< i 20000)
                         (let ((v (call-with-continuation-prompt
                                   (lambda ()
                                     (if (continuation-prompt-available? tag) 1 0))
                                   tag)))
                           (lp (fx+ i 1) (fx+ acc v)))
                         acc)))
              (s1 (##process-statistics))
              (gc1 (inexact->exact (round (f64vector-ref s1 6)))))
         (test-equal 20000 sum)
         (test-equal gc0 gc1)))
     tag)
    (test-equal 0 (srfi/226#%tc-win-sp st))
    ;; Strict zero zombie retention across all 144 slots after unwind
    (let check1 ((i 0))
      (if (fx< i (vector-length slots))
          (begin (test-equal #f (vector-ref slots i)) (check1 (fx+ i 1)))))))

;; S2. Half-Window Hysteresis (CAP=16, HALF=8): deep recursion (depth 64 = 4*CAP)
;;     + CAP-boundary oscillation verifying monotonic visibility, bounded win-sp,
;;     and exact clean unwind.
(let* ((depth 64)
       (tags (let ((v (make-vector depth #f)))
               (let lp ((i 0))
                 (if (fx< i depth)
                     (begin (vector-set! v i (make-continuation-prompt-tag i))
                            (lp (fx+ i 1)))))
               v))
       (st (srfi/226#%tc-current)))
  (let recurse ((d 0))
    (if (fx= d depth)
        (begin
          ;; All 64 tags (spanning spilled mc_tail + hot win-slots) MUST be visible
          (let chk ((k 0))
            (if (fx< k depth)
                (begin
                  (test-equal #t (continuation-prompt-available? (vector-ref tags k)))
                  (chk (fx+ k 1)))))
          (test-equal #t (fx<= (srfi/226#%tc-win-sp st) 16))
          ;; Oscillate 500 times across the CAP=16 spill boundary
          (let osc ((r 0) (acc 0))
            (if (fx< r 500)
                (let ((v (call-with-continuation-prompt
                          (lambda ()
                            (call-with-continuation-prompt
                             (lambda () 1)
                             (vector-ref tags 1)))
                          (vector-ref tags 0))))
                  (osc (fx+ r 1) (fx+ acc v)))
                (test-equal 500 acc)))
          'deep-ok)
        (let ((res (call-with-continuation-prompt
                    (lambda () (recurse (fx+ d 1)))
                    (vector-ref tags d))))
          (test-equal 'deep-ok res)
          res)))
  (test-equal 0 (srfi/226#%tc-win-sp st))
  (test-equal '() (srfi/226#%tc-mc st)))

;; S3. Minor Copying GC Root Scanning on Mature Mounted Shadow Window:
;;     Promote %tc-state & win-slots to mature, push 12 nested prompts holding
;;     freshly-allocated YOUNG handler closures & YOUNG vectors (pushed with
;;     zero generational write barriers!), trigger Minor GC mid-stack, and verify
;;     every young handler and payload survives intact on abort & normal return.
(let ((outer-tag (make-continuation-prompt-tag 's3-outer)))
  (call-with-continuation-prompt (lambda () #t) outer-tag)
  (##gc)
  (##gc)
  (let* ((n-levels 12)
         (tags (let ((v (make-vector n-levels #f)))
                 (let lp ((i 0))
                   (if (fx< i n-levels)
                       (begin (vector-set! v i (make-continuation-prompt-tag i))
                              (lp (fx+ i 1)))))
                 v)))
    ;; Test 3a: Minor GC mid-stack + abort to each level's young handler
    (let lvl ((target 0))
      (if (fx< target n-levels)
          (let ((got
                 (let push ((i 0))
                   (let* ((young-vec (vector 's3-payload i (fx* i 17)))
                          (young-handler (lambda (x) (list (vector-ref young-vec 0)
                                                           (vector-ref young-vec 1)
                                                           (vector-ref young-vec 2)
                                                           x))))
                     (call-with-continuation-prompt
                      (lambda ()
                        (if (fx< (fx+ i 1) n-levels)
                            (push (fx+ i 1))
                            (begin
                              ;; Churn nursery heavily to force Minor GC while all 12
                              ;; young handlers sit unbarriered in mature win-slots!
                              (let churn ((k 0) (g '()))
                                (if (fx< k 20000)
                                    (churn (fx+ k 1) (vector k (fx+ k 1) (fx+ k 2) (fx+ k 3)))
                                    g))
                              (##gc)
                              (abort-current-continuation (vector-ref tags target) 'aborted))))
                      (vector-ref tags i)
                      young-handler)))))
            (test-equal (list 's3-payload target (fx* target 17) 'aborted) got)
            (lvl (fx+ target 1)))))))

;; S4. Destructive Window-Slice Abort vs Non-Destructive call/comp Full-Window Freeze
(let ((t0 (make-continuation-prompt-tag 's4-0))
      (t1 (make-continuation-prompt-tag 's4-1))
      (t2 (make-continuation-prompt-tag 's4-2))
      (t3 (make-continuation-prompt-tag 's4-3))
      (t4 (make-continuation-prompt-tag 's4-4))
      (st (srfi/226#%tc-current)))
  ;; 4a. Destructive abort hitting t2 MUST clear [2..4] while keeping [0..1] in window
  (let ((res
         (call-with-continuation-prompt
          (lambda ()
            (call-with-continuation-prompt
             (lambda ()
               (let ((inner
                      (call-with-continuation-prompt
                       (lambda ()
                         (call-with-continuation-prompt
                          (lambda ()
                            (call-with-continuation-prompt
                             (lambda ()
                               (abort-current-continuation t2 'hit-t2))
                             t4 (lambda (v) (list 'wrong-t4 v))))
                          t3 (lambda (v) (list 'wrong-t3 v))))
                       t2 (lambda (v) (list 'ok-t2 v)))))
                 ;; Outer t0 and t1 MUST still be live in win-slots (win-sp == 2)!
                 (test-equal 2 (srfi/226#%tc-win-sp st))
                 (test-equal #t (continuation-prompt-available? t0))
                 (test-equal #t (continuation-prompt-available? t1))
                 (test-equal #f (continuation-prompt-available? t2))
                 inner))
             t1 (lambda (v) v)))
          t0 (lambda (v) v))))
    (test-equal '(ok-t2 hit-t2) res)
    (test-equal 0 (srfi/226#%tc-win-sp st)))

  ;; 4b. Non-destructive call/comp MUST freeze entire window (win-sp -> 0) so
  ;;     multiple replays never alias or corrupt subsequent shadow-window pushes
  (let ((saved-k #f))
    (let ((r0
           (call-with-continuation-prompt
            (lambda ()
              (let ((x (call-with-composable-continuation
                        (lambda (k)
                          ;; Window MUST be frozen (win-sp == 0) immediately after capture
                          (test-equal 0 (srfi/226#%tc-win-sp st))
                          (set! saved-k k)
                          10)
                        t0)))
                ;; New prompt pushed AFTER freeze grows freshly from win-slots[0]
                (call-with-continuation-prompt
                 (lambda () (fx+ x 5))
                 t1)))
            t0)))
      (test-equal 15 r0)
      (test-equal 25 (call-with-continuation-prompt (lambda () (saved-k 20)) t0))
      (test-equal 105 (call-with-continuation-prompt (lambda () (saved-k 100)) t0))
      (test-equal 0 (srfi/226#%tc-win-sp st)))))

;; S5. Multi-Thread SMP Suspend-Dirtying + Mount-Boundary Eager Blackening +
;;     Concurrent Major SATB GC Stress across native Gambit threads
(let* ((n-threads 8)
       (done (make-atomic-fxbox 0))
       (bad (make-atomic-fxbox 0))
       (threads
        (let mk ((tid 0) (acc '()))
          (if (fx< tid n-threads)
              (mk (fx+ tid 1)
                  (cons
                   (thread-start!
                    (make-thread
                     (lambda ()
                       (let ((base-tag (make-continuation-prompt-tag tid)))
                         ;; Promote this thread's %tc-state & win-slots to mature
                         (call-with-continuation-prompt (lambda () #t) base-tag)
                         (let round ((r 0))
                           (if (fx< r 40)
                               (let* ((young-token (vector 'thr tid r (fx+ tid (fx* r 31))))
                                      (inner-tag (make-continuation-prompt-tag r))
                                      (ans
                                       (call-with-continuation-prompt
                                        (lambda ()
                                          ;; Nested depth 18 triggers CAP/2 hysteresis spill +
                                          ;; thread-yield! exercises ___THREAD_SAVE (Suspend-Dirtying)
                                          ;; & ___THREAD_RESTORE (Mount Barrier) across GC epochs!
                                          (let dive ((d 0))
                                            (if (fx= d 18)
                                                (begin
                                                  (thread-yield!)
                                                  (if (fx= (fxand r 3) 0)
                                                      (abort-current-continuation inner-tag young-token)
                                                      (vector-ref young-token 3)))
                                                (call-with-continuation-prompt
                                                 (lambda () (dive (fx+ d 1)))
                                                 (if (fx= d 5) inner-tag (make-continuation-prompt-tag d))
                                                 (lambda (tok) (vector-ref tok 3))))))
                                        base-tag)))
                                 (if (not (fx= ans (fx+ tid (fx* r 31))))
                                     (atomic-fxbox+/fetch! bad 1))
                                 (round (fx+ r 1)))))
                         (atomic-fxbox+/fetch! done 1)))))
                   acc))
              acc))))
  ;; Concurrent GC stressor forcing repeated Minor + Major collections while
  ;; worker threads suspend/mount mature shadow windows holding young objects
  (let gc-loop ((k 0))
    (if (fx< k 15)
        (begin
          (let alloc ((j 0) (sink '()))
            (if (fx< j 8000) (alloc (fx+ j 1) (cons (vector j k) sink))))
          (##gc)
          (thread-yield!)
          (gc-loop (fx+ k 1)))))
  (for-each thread-join! threads)
  (test-equal n-threads (atomic-fxbox-ref done))
  (test-equal 0 (atomic-fxbox-ref bad)))

;; S6: Read-only mark inspection (`continuation-mark-set-first` and
;; `current-continuation-marks`) MUST NOT freeze the active shadow window,
;; and multi-value prompt returns MUST pop directly from `win-slots` with
;; zero zombie retention.
(let ((t1 (make-continuation-prompt-tag 's6-outer))
      (t2 (make-continuation-prompt-tag 's6-inner))
      (mk (make-continuation-mark-key 's6-k)))
  (call-with-values
   (lambda ()
     (call-with-continuation-prompt
      (lambda ()
        (with-continuation-mark mk 'outer-val
          (call-with-continuation-prompt
           (lambda ()
             (let* ((st (srfi/226#%tc-current))
                    (sp-before (srfi/226#%tc-win-sp st))
                    (v-inner (continuation-mark-set-first #f mk 'none t2))
                    (v-outer (continuation-mark-set-first #f mk 'none t1))
                    (cms (current-continuation-marks t1))
                    (sp-after (srfi/226#%tc-win-sp st)))
               ;; Window remained live and unfrozen across both mark reads!
               (test-assert (fx>= sp-before 2))
               (test-equal sp-before sp-after)
               (test-equal 'none v-inner)
               (test-equal 'outer-val v-outer)
               (test-equal '(outer-val) (continuation-mark-set->list cms mk t1))
               (values 11 22 33)))
           t2)))
      t1))
   (lambda (a b c)
     (test-equal '(11 22 33) (list a b c))
     ;; Verify top-level shadow window drained cleanly with zero zombie slots
     (let* ((st (srfi/226#%tc-current))
            (slots (srfi/226#%tc-win-slots st)))
       (test-equal 0 (srfi/226#%tc-win-sp st))
       (let check ((i 0))
         (if (fx< i (vector-length slots))
             (begin (test-equal #f (vector-ref slots i))
                    (check (fx+ i 1)))))))))

;;;============================================================================

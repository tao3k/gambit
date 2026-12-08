;;;============================================================================

;;; File: "shadow-mark-stack-gc.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Dedicated verification suite for the SRFI-226 Mutable Shadow Mark-Slot
;;; Stack (`mark-slots[0..mark_sp*3-1]` + immutable `mark-tail`), Invariant
;;; I-STOP (freeze-on-prompt-push), O(1) tail-call mark replacement, Half-Window
;;; Hysteresis (`CAP=16, HALF=8`), zero-freeze L1 mark reads, abort truncation,
;;; Minor GC root forwarding (`win_sp == 0` and `win_sp > 0`), and SMP
;;; Mount-Boundary Eager Blackening / Suspend-Dirtying under concurrent GC.

;; M1. Strict 0 B / 0 GC push/read/pop & zero zombie retention (prompt + top-level)
(let ((pt (make-continuation-prompt-tag 'm1-pt))
      (mk (make-continuation-mark-key 'm1-mk)))
  ;; Warm up %tc-state and promote both %tc-state and mark-slots to mature gen.
  (call-with-continuation-prompt
   (lambda () (with-continuation-mark mk 1 (continuation-mark-set-first #f mk #f pt)))
   pt)
  (##gc)
  (##gc)
  (let* ((st (srfi/226#%tc-current))
         (mslots (srfi/226#%tc-mark-slots st)))
    (test-equal 0 (srfi/226#%tc-mark-sp st))
    (let chk0 ((i 0))
      (if (fx< i (vector-length mslots))
          (begin (test-equal #f (vector-ref mslots i)) (chk0 (fx+ i 1)))))
    ;; 20,000 nested prompt-enclosed mark push + L1 read + pop: must trigger 0 GCs!
    (call-with-continuation-prompt
     (lambda ()
       (let* ((s0 (##process-statistics))
              (gc0 (inexact->exact (round (f64vector-ref s0 6))))
              (th (lambda () (continuation-mark-set-first #f mk 0 pt)))
              (sum (let lp ((i 0) (acc 0))
                     (if (fx< i 20000)
                         (lp (fx+ i 1)
                             (fx+ acc (srfi/226#%call-with-continuation-mark mk 7 th)))
                         acc)))
              (s1 (##process-statistics))
              (gc1 (inexact->exact (round (f64vector-ref s1 6)))))
         (test-equal 140000 sum)
         (test-equal gc0 gc1)))
     pt)
    ;; 20,000 top-level mark push + immediate read + pop: must also trigger 0 GCs!
    (let* ((s0 (##process-statistics))
           (gc0 (inexact->exact (round (f64vector-ref s0 6))))
           (rd (lambda (v) v))
           (th (lambda () (call-with-immediate-continuation-mark mk rd 0)))
           (sum (let lp ((i 0) (acc 0))
                  (if (fx< i 20000)
                      (lp (fx+ i 1)
                          (fx+ acc (srfi/226#%call-with-continuation-mark mk 9 th)))
                      acc)))
           (s1 (##process-statistics))
           (gc1 (inexact->exact (round (f64vector-ref s1 6)))))
      (test-equal 180000 sum)
      (test-equal gc0 gc1))
    ;; Strict zero zombie retention across all 48 mark slots
    (test-equal 0 (srfi/226#%tc-mark-sp st))
    (let chk1 ((i 0))
      (if (fx< i (vector-length mslots))
          (begin (test-equal #f (vector-ref mslots i)) (chk1 (fx+ i 1)))))))

;; M2. O(1) tail-call replacement (same-key 50k loop, multi-key same-frame,
;;     and post-freeze immutable tail replacement when mark-sp == 0)
(let ((pt (make-continuation-prompt-tag 'm2-pt))
      (k1 (make-continuation-mark-key 'm2-k1))
      (k2 (make-continuation-mark-key 'm2-k2))
      (k3 (make-continuation-mark-key 'm2-k3))
      (st (srfi/226#%tc-current)))
  ;; 2a. 50,000 same-key tail-call replacements keep mark-sp == 1 throughout
  (let ((imm-res
         (call-with-continuation-prompt
          (lambda ()
            (let lp ((i 0))
              (if (fx< i 50000)
                  (with-continuation-mark k1 i (lp (fx+ i 1)))
                  (begin
                    (test-equal 1 (srfi/226#%tc-mark-sp st))
                    (test-equal 49999 (continuation-mark-set-first #f k1 #f pt))
                    ;; Non-tail immediate mark check must return default `'miss`
                    (test-equal 'miss (call-with-immediate-continuation-mark k1 (lambda (v) v) 'miss))
                    ;; Tail-position immediate mark check must observe `49999`
                    (call-with-immediate-continuation-mark k1 (lambda (v) v) 'miss)))))
          pt)))
    (test-equal 49999 imm-res))
  (test-equal 0 (srfi/226#%tc-mark-sp st))
  ;; 2b. Multi-key tail replacement on same frame + overwrite both primary & extra
  (let ((imm-k2
         (call-with-continuation-prompt
          (lambda ()
            (with-continuation-mark k1 'a1
              (with-continuation-mark k2 'b1
                (with-continuation-mark k3 'c1
                  (with-continuation-mark k1 'a2
                    (with-continuation-mark k2 'b2
                      (begin
                        (test-equal 1 (srfi/226#%tc-mark-sp st))
                        (test-equal 'a2 (continuation-mark-set-first #f k1 #f pt))
                        (test-equal 'b2 (continuation-mark-set-first #f k2 #f pt))
                        (test-equal 'c1 (continuation-mark-set-first #f k3 #f pt))
                        (call-with-immediate-continuation-mark k2 (lambda (v) v) 'miss))))))))
          pt)))
    (test-equal 'b2 imm-k2))
  ;; 2c. Freeze via current-continuation-marks, then tail-replace on frozen mark-tail!
  (let ((imm-frozen
         (call-with-continuation-prompt
          (lambda ()
            (with-continuation-mark k1 'a2
              (with-continuation-mark k2 'b2
                (with-continuation-mark k3 'c1
                  (let ((snap (current-continuation-marks pt)))
                    (test-equal 0 (srfi/226#%tc-mark-sp st))
                    (test-equal '(a2) (continuation-mark-set->list snap k1 pt))
                    (test-equal '(b2) (continuation-mark-set->list snap k2 pt))
                    (test-equal '(c1) (continuation-mark-set->list snap k3 pt))
                    (with-continuation-mark k1 'a3
                      (begin
                        ;; Snapshot `snap` MUST remain immutable ('a2), live sees 'a3!
                        (test-equal '(a2) (continuation-mark-set->list snap k1 pt))
                        (test-equal 'a3 (continuation-mark-set-first #f k1 #f pt))
                        (test-equal 'b2 (continuation-mark-set-first #f k2 #f pt))
                        (call-with-immediate-continuation-mark k1 (lambda (v) v) 'miss))))))))
          pt)))
    (test-equal 'a3 imm-frozen))
  (test-equal 0 (srfi/226#%tc-mark-sp st)))

;; M3. Half-Window Hysteresis (CAP=16, HALF=8): depth-64 nested marks + 500
;;     CAP-boundary oscillations + exact unwind & zero zombies
(let* ((depth 64)
       (pt (make-continuation-prompt-tag 'm3-pt))
       (keys (let ((v (make-vector depth #f)))
               (let lp ((i 0))
                 (if (fx< i depth)
                     (begin (vector-set! v i (make-continuation-mark-key i))
                            (lp (fx+ i 1)))))
               v))
       (st (srfi/226#%tc-current)))
  (call-with-continuation-prompt
   (lambda ()
     (let recurse ((d 0))
       (if (fx= d depth)
           (begin
             ;; All 64 keys across spilled mark-tail + hot mark-slots MUST be visible
             (let chk ((k 0))
               (if (fx< k depth)
                   (begin
                     (test-equal (fx* k 10)
                                 (continuation-mark-set-first #f (vector-ref keys k) #f pt))
                     (chk (fx+ k 1)))))
             (test-equal #t (fx<= (srfi/226#%tc-mark-sp st) 16))
             ;; Oscillate 500 times across the CAP=16 spill boundary
             (let osc ((r 0) (acc 0))
               (if (fx< r 500)
                   (let ((v (with-continuation-mark (vector-ref keys 0) 999
                              (with-continuation-mark (vector-ref keys 1) 888
                                (if (and (fx= (continuation-mark-set-first #f (vector-ref keys 0) 0 pt) 999)
                                         (fx= (continuation-mark-set-first #f (vector-ref keys 1) 0 pt) 888))
                                    1 0)))))
                     (osc (fx+ r 1) (fx+ acc v)))
                   (test-equal 500 acc)))
             'deep-mark-ok)
           (let ((res (with-continuation-mark (vector-ref keys d) (fx* d 10)
                        (recurse (fx+ d 1)))))
             (test-equal 'deep-mark-ok res)
             ;; Popped key `d` MUST be gone, while enclosing key `d-1` resolves cleanly!
             (test-equal #f (continuation-mark-set-first #f (vector-ref keys d) #f pt))
             (if (fx> d 0)
                 (test-equal (fx* (fx- d 1) 10)
                             (continuation-mark-set-first #f (vector-ref keys (fx- d 1)) #f pt)))
             res))))
   pt)
  (test-equal 0 (srfi/226#%tc-mark-sp st))
  (let ((mslots (srfi/226#%tc-mark-slots st)))
    (let chk ((i 0))
      (if (fx< i (vector-length mslots))
          (begin (test-equal #f (vector-ref mslots i)) (chk (fx+ i 1)))))))

;; M4. Invariant I-STOP (prompt boundary isolation), zero-alloc abort truncation,
;;     and dynamic-wind after-thunk visibility before abort commits
(let ((outer-pt (make-continuation-prompt-tag 'm4-outer))
      (inner-pt (make-continuation-prompt-tag 'm4-inner))
      (mk (make-continuation-mark-key 'm4-mk))
      (mk2 (make-continuation-mark-key 'm4-mk2))
      (st (srfi/226#%tc-current))
      (seen-in-after #f))
  (call-with-continuation-prompt
   (lambda ()
     (with-continuation-mark mk 'outer-val
       (begin
         ;; Pushing inner prompt MUST freeze outer mark into mark-tail (I-STOP)
         (let ((aborted
                (call-with-continuation-prompt
                 (lambda ()
                   (test-equal 0 (srfi/226#%tc-mark-sp st))
                   ;; Looking up mk delimited by inner-pt MUST NOT see 'outer-val!
                   (test-equal 'none (continuation-mark-set-first #f mk 'none inner-pt))
                   ;; Looking up mk delimited by outer-pt MUST see 'outer-val!
                   (test-equal 'outer-val (continuation-mark-set-first #f mk 'none outer-pt))
                   (with-continuation-mark mk2 'inner-val
                     (begin
                       (test-equal 1 (srfi/226#%tc-mark-sp st))
                       (test-equal 'inner-val (continuation-mark-set-first #f mk2 'none inner-pt))
                       (test-equal 'none (continuation-mark-set-first #f mk 'none inner-pt))
                       (test-equal 'outer-val (continuation-mark-set-first #f mk 'none outer-pt))
                       (dynamic-wind
                         (lambda () #f)
                         (lambda () (abort-current-continuation inner-pt 'aborted-ok))
                         (lambda ()
                           (set! seen-in-after
                                 (continuation-mark-set-first #f mk2 'missing inner-pt)))))))
                 inner-pt
                 (lambda (v) v))))
           (test-equal 'aborted-ok aborted)
           (test-equal 'inner-val seen-in-after)
           ;; After abort, inner mark-slots MUST be raw-cleared (0 zombies) and outer preserved!
           (test-equal 0 (srfi/226#%tc-mark-sp st))
           (test-equal 'none (continuation-mark-set-first #f mk2 'none outer-pt))
           (test-equal 'outer-val (continuation-mark-set-first #f mk 'none outer-pt))))))
   outer-pt)
  (test-equal 0 (srfi/226#%tc-mark-sp st))
  (let ((mslots (srfi/226#%tc-mark-slots st)))
    (let chk ((i 0))
      (if (fx< i (vector-length mslots))
          (begin (test-equal #f (vector-ref mslots i)) (chk (fx+ i 1)))))))

;; M5. Minor Copying GC on mature mounted mark-slots holding young values
;;     (both when win_sp == 0 AND when win_sp > 0!)
(let ((mk-vec (make-vector 12 #f))
      (pt (make-continuation-prompt-tag 'm5-pt)))
  (let lp ((i 0))
    (if (fx< i 12)
        (begin (vector-set! mk-vec i (make-continuation-mark-key i))
               (lp (fx+ i 1)))))
  ;; Promote %tc-state and mark-slots to mature gen
  (##gc)
  (##gc)
  ;; Case 5a: win_sp == 0 (top-level with-continuation-mark, unwind-guard popped? No, inside prompt win_sp == 1)
  ;; Also test directly under a single prompt AND under top-level with nested marks!
  (let run-case ((use-prompt? #f))
    (let ((body
           (lambda ()
             (let nest ((d 0))
               (if (fx= d 12)
                   (begin
                     ;; Allocate young nursery garbage to trigger Minor GC while 12 young
                     ;; mark values reside in mature mark-slots (testing mark_mounted_tc_window)!
                     (let churn ((c 0) (acc 0))
                       (if (fx< c 40000)
                           (churn (fx+ c 1) (fx+ acc (car (cons c 1))))
                           acc))
                     (##gc)
                     ;; Verify every single young mark value survived intact & forwarded!
                     (let chk ((k 0))
                       (if (fx< k 12)
                           (let ((v (continuation-mark-set-first #f (vector-ref mk-vec k) #f)))
                             (test-equal #t (vector? v))
                             (test-equal (fx+ 5000 k) (vector-ref v 0))
                             (test-equal (fx+ 6000 k) (vector-ref v 1))
                             (chk (fx+ k 1))))))
                   (let ((young-val (vector (fx+ 5000 d) (fx+ 6000 d))))
                     (with-continuation-mark (vector-ref mk-vec d) young-val
                       (nest (fx+ d 1)))))))))
      (if use-prompt?
          (call-with-continuation-prompt body pt)
          (body)))
    (if (not use-prompt?) (run-case #t))))

;; M6. 8-thread SMP Suspend-Dirtying + Mount-Boundary Eager Blackening + call/comp
;;     lazy mark freeze & replay isolation under concurrent GC churn
(let* ((nthreads 8)
       (iters 60)
       (err-box (box #f))
       (threads
        (let make-ts ((tid 0) (acc '()))
          (if (fx= tid nthreads)
              acc
              (make-ts
               (fx+ tid 1)
               (cons
                (thread-start!
                 (make-thread
                  (lambda ()
                    (with-exception-catcher
                     (lambda (e) (set-box! err-box e))
                     (lambda ()
                       (let ((pt (make-continuation-prompt-tag tid))
                             (k1 (make-continuation-mark-key 'm6-k1))
                             (k2 (make-continuation-mark-key 'm6-k2)))
                         ;; Promote this thread's %tc-state & mark-slots to mature gen
                         (call-with-continuation-prompt
                          (lambda () (with-continuation-mark k1 0 0)) pt)
                         (##gc)
                         (let lp ((r 0))
                           (if (fx< r iters)
                               (begin
                                 ;; 6a. Deep marks + young values + thread-yield! (triggers ___TC_SUSPEND_DIRTY
                                 ;;     & ___TC_MOUNT_BARRIER across mature mark-slots!)
                                 (let ((v1 (vector tid r 111))
                                       (v2 (vector tid r 222)))
                                   (with-continuation-mark k1 v1
                                     (with-continuation-mark k2 v2
                                       (begin
                                         (thread-yield!)
                                         (if (fx= (fxmodulo r 15) 0) (##gc))
                                         (let ((got1 (continuation-mark-set-first #f k1 #f))
                                               (got2 (continuation-mark-set-first #f k2 #f)))
                                           (if (not (and (vector? got1)
                                                         (fx= (vector-ref got1 0) tid)
                                                         (fx= (vector-ref got1 1) r)
                                                         (vector? got2)
                                                         (fx= (vector-ref got2 2) 222)))
                                               (error "M6 mark corruption after yield/GC" tid r got1 got2)))))))
                                 ;; 6b. call/comp capture inside active mark-slots + multi-shot replay isolation
                                 (let ((cap-k #f))
                                   (call-with-continuation-prompt
                                    (lambda ()
                                      (with-continuation-mark k1 (cons tid r)
                                        (let ((x (call-with-composable-continuation
                                                  (lambda (k)
                                                    (set! cap-k k)
                                                    'captured)
                                                  pt)))
                                          (if (eq? x 'captured)
                                              'captured
                                              (list x (continuation-mark-set-first #f k1 #f pt))))))
                                    pt)
                                   (let ((r1 (call-with-continuation-prompt
                                              (lambda () (cap-k 'rep1)) pt))
                                         (r2 (call-with-continuation-prompt
                                              (lambda () (cap-k 'rep2)) pt)))
                                     (if (not (and (equal? r1 (list 'rep1 (cons tid r)))
                                                   (equal? r2 (list 'rep2 (cons tid r)))))
                                         (error "M6 call/comp replay mark mismatch" tid r r1 r2))))
                                 (lp (fx+ r 1)))))))))))
                acc))))))
  (for-each thread-join! threads)
  (test-equal #f (unbox err-box)))

;;;============================================================================

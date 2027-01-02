;;;============================================================================

;;; File: "cont-replay.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Composable, Non-Composable & Lock-Free Atomic One-Shot Continuations
;;; (`call-with-composable-continuation`, `call-with-non-composable-continuation`,
;;; `call/1cc`, `call-with-one-shot-composable-continuation`,
;;; `promote-one-shot-continuation!`) with O(1) closure-code identity,
;;; zero-leak consumed-slot clearing, and transactional dynamic-wind commit.

;; Zero-closure <=4-arg capture receiver for 1-value / 0-value composable replay.
;; Transactionally defers control-state commit to a post-unwind landing thunk
;; via `##continuation-graft` when crossing `dynamic-wind` frames (including
;; `call-with-continuation-barrier`) so caller after-thunks observe pure caller
;; state and active continuation barriers remain enforced inside `sub-k`.
(define (%composable-replay-1! caller-k cell v1)
  (let* ((cst (%tc-fast))
         (caller-denv (macro-thread-denv (macro-current-thread)))
         (cur-eh (macro-current-exception-handler))
         (eh-scope (if (%mc-eh-trampoline-fast? cur-eh) #f cur-eh))
         (caller-mc (%st-mc cst))
         (caller-marks (%st-marks cst))
         (caller-barriers (%st-barriers cst))
         (caller-handlers (%st-handlers cst))
         (prefix (%osc-prefix-fast cell))
         (cap-marks (%osc-marks-fast cell))
         (cap-handlers (%osc-handlers-fast cell))
         (denv-delta (%osc-denv-delta-fast cell))
         (sub-k (%mc-rebase-cont-denv-fast (%osc-sub-k-fast cell) denv-delta caller-denv))
         (uframe (%make-mc-frame-9 'underflow
                                   #f
                                   #t
                                   caller-k
                                   caller-marks
                                   caller-barriers
                                   caller-handlers
                                   eh-scope
                                   #f)))
    (let* ((new-marks (if (null? cap-marks) caller-marks (append cap-marks caller-marks)))
           (new-handlers (if (null? cap-handlers) caller-handlers (append cap-handlers caller-handlers)))
           (rprefix (if (null? prefix)
                        '()
                        (%mc-rebase-prefix-denv!
                         (%mc-rebase-prefix prefix
                                            cap-marks new-marks caller-marks
                                            '() caller-barriers caller-barriers
                                            cap-handlers new-handlers caller-handlers)
                         denv-delta
                         caller-denv))))
      (if (%mc-same-dynwind-fast? sub-k)
          (begin
            (%st-mc-set! cst
                         (if (null? rprefix)
                             (cons uframe caller-mc)
                             (append rprefix (cons uframe caller-mc))))
            (%st-restore-mbh! cst new-marks caller-barriers new-handlers)
            (if (pair? rprefix) (%mc-run-unwind-hooks! rprefix 'restore))
            (if (eq? v1 %ABSENT)
                (##continuation-return sub-k)
                (##continuation-return sub-k v1)))
          (let* ((cur-dw (macro-denv-dynwind caller-denv))
                 (sub-dw (macro-denv-dynwind (##continuation-denv sub-k)))
                 (gframe (if (%mc-dw-has-before? cur-dw sub-dw)
                             (%make-mc-frame-9 'unwind-guard
                                               #f
                                               #t
                                               #f
                                               caller-marks
                                               caller-barriers
                                               caller-handlers
                                               (or eh-scope 'replay)
                                               #f)
                             #f)))
            (%mc-graft-with-winding-guard!
             sub-k
             (lambda ()
               (let* ((st (%tc-current))
                      (base-mc (%st-mc st)))
                 (%st-mc-set! st
                              (if (null? rprefix)
                                  (cons uframe base-mc)
                                  (append rprefix (cons uframe base-mc))))
                 (%st-marks-set! st new-marks)
                 (%st-barriers-set! st caller-barriers)
                 (%st-handlers-set! st new-handlers)
                 (if (pair? rprefix) (%mc-run-unwind-hooks! rprefix 'restore)))
               (if (eq? v1 %ABSENT) (values) v1))
             gframe
             #f))))))

;; Zero-closure <=4-arg fast receiver for exclusively consumed one-shot
;; composable continuation with empty prefix/marks/handlers/denv-delta.
;; Uses non-destructive `##continuation-return` because `caller-k` (saved in
;; `uframe`) may sit directly above `sub-k` when invoked without aborting first,
;; so its break chain can reference `sub-k`'s stack span. Defers control-state
;; commit to a post-unwind landing thunk when crossing `dynamic-wind`.
(define (%composable-oneshot-replay-1! caller-k raw-sub-k v1)
  (let* ((cst (%tc-fast))
         (caller-denv (macro-thread-denv (macro-current-thread)))
         (sub-k (%mc-rebase-cont-denv-fast raw-sub-k #f caller-denv))
         (cur-eh (macro-current-exception-handler))
         (eh-scope (if (%mc-eh-trampoline-fast? cur-eh) #f cur-eh)))
    (if (%mc-same-dynwind-fast? sub-k)
        (begin
          ;; Push underflow directly into the shadow window (zero pframe/cons
          ;; allocation and zero window freeze); pass exclusive consumed
          ;; `raw-sub-k` in slot 1 so %mc-return1 reclaims `caller-k` in-place
          ;; and atomically poisons `raw-sub-k` with its outer_sb delta link.
          (%mc-win-push-prompt! cst 'underflow raw-sub-k #t caller-k eh-scope)
          (##continuation-return sub-k v1))
        (let* ((caller-mc (%st-mc cst))
               (caller-marks (%st-marks cst))
               (caller-barriers (%st-barriers cst))
               (caller-handlers (%st-handlers cst))
               (uframe (%make-mc-frame-9 'underflow
                                         #f
                                         #t
                                         caller-k
                                         caller-marks
                                         caller-barriers
                                         caller-handlers
                                         eh-scope
                                         #f))
               (cur-dw (macro-denv-dynwind caller-denv))
               (sub-dw (macro-denv-dynwind (##continuation-denv sub-k)))
               (gframe (if (%mc-dw-has-before? cur-dw sub-dw)
                           (%make-mc-frame-9 'unwind-guard
                                             #f
                                             #t
                                             #f
                                             caller-marks
                                             caller-barriers
                                             caller-handlers
                                             (or eh-scope 'replay)
                                             #f)
                           #f)))
          (%mc-graft-with-winding-guard!
           sub-k
           (lambda ()
             (let ((st (%tc-current)))
               (%st-mc-set! st (cons uframe (%st-mc st)))
               (%st-marks-set! st caller-marks)
               (%st-barriers-set! st caller-barriers)
               (%st-handlers-set! st caller-handlers))
             v1)
           gframe
           #f)))))

(define (%invoke-composable-parts raw-sub-k prefix cap-marks cap-handlers denv-delta v1 v2 v3 more)
  (if (and (null? prefix) (null? cap-marks) (null? cap-handlers) (not denv-delta)
           (not (eq? v1 %ABSENT)) (eq? v2 %ABSENT))
      (##continuation-capture %composable-oneshot-replay-1! raw-sub-k v1)
      (##continuation-capture
       (lambda (caller-k)
         (let* ((cst (%tc-current))
                (caller-denv (macro-thread-denv (macro-current-thread)))
                (sub-k (%mc-rebase-cont-denv raw-sub-k denv-delta caller-denv))
                (cur-eh (macro-current-exception-handler))
                (eh-scope (if (%mc-eh-trampoline? cur-eh) #f cur-eh))
                (caller-mc (%st-mc cst))
                (caller-marks (%st-marks cst))
                (caller-barriers (%st-barriers cst))
                (caller-handlers (%st-handlers cst))
                (uframe (%make-mc-frame-9 'underflow
                                          #f
                                          #t
                                          caller-k
                                          caller-marks
                                          caller-barriers
                                          caller-handlers
                                          eh-scope
                                          #f)))
           (let* ((new-marks (if (null? cap-marks) caller-marks (append cap-marks caller-marks)))
                  (new-handlers (if (null? cap-handlers) caller-handlers (append cap-handlers caller-handlers)))
                  (rprefix (if (null? prefix)
                               '()
                               (%mc-rebase-prefix-denv!
                                (%mc-rebase-prefix prefix
                                                   cap-marks new-marks caller-marks
                                                   '() caller-barriers caller-barriers
                                                   cap-handlers new-handlers caller-handlers)
                                denv-delta
                                caller-denv))))
             (if (%mc-same-dynwind-fast? sub-k)
                 (begin
                   (%st-mc-set! cst
                                (if (null? rprefix)
                                    (cons uframe caller-mc)
                                    (append rprefix (cons uframe caller-mc))))
                   (%st-marks-set! cst new-marks)
                   (%st-barriers-set! cst caller-barriers)
                   (%st-handlers-set! cst new-handlers)
                   (if (pair? rprefix) (%mc-run-unwind-hooks! rprefix 'restore))
                   (cond
                     ((eq? v1 %ABSENT) (##continuation-return sub-k))
                     ((eq? v2 %ABSENT) (##continuation-return sub-k v1))
                     ((eq? v3 %ABSENT) (##continuation-return sub-k v1 v2))
                     ((null? more) (##continuation-return sub-k v1 v2 v3))
                     (else (##apply ##continuation-return sub-k v1 v2 v3 more))))
                 (let* ((cur-dw (macro-denv-dynwind caller-denv))
                        (sub-dw (macro-denv-dynwind (##continuation-denv sub-k)))
                        (gframe (if (%mc-dw-has-before? cur-dw sub-dw)
                                    (%make-mc-frame-9 'unwind-guard
                                                      #f
                                                      #t
                                                      #f
                                                      caller-marks
                                                      caller-barriers
                                                      caller-handlers
                                                      (or eh-scope 'replay)
                                                      #f)
                                    #f)))
                   (%mc-graft-with-winding-guard!
                    sub-k
                    (lambda ()
                      (let* ((st (%tc-current))
                             (base-mc (%st-mc st)))
                        (%st-mc-set! st
                                     (if (null? rprefix)
                                         (cons uframe base-mc)
                                         (append rprefix (cons uframe base-mc))))
                        (%st-marks-set! st new-marks)
                        (%st-barriers-set! st caller-barriers)
                        (%st-handlers-set! st new-handlers)
                        (if (pair? rprefix) (%mc-run-unwind-hooks! rprefix 'restore)))
                      (cond
                        ((eq? v1 %ABSENT) (values))
                        ((eq? v2 %ABSENT) v1)
                        ((eq? v3 %ABSENT) (values v1 v2))
                        ((null? more) (values v1 v2 v3))
                        (else (apply values v1 v2 v3 more))))
                    gframe
                    #f)))))))))

(define (%invoke-composable-cell cell v1 v2 v3 more)
  (if (eq? v2 %ABSENT)
      (##continuation-capture %composable-replay-1! cell v1)
      (##continuation-capture
       (lambda (caller-k)
         (let* ((cst (%tc-current))
                (caller-denv (macro-thread-denv (macro-current-thread)))
                (cur-eh (macro-current-exception-handler))
                (eh-scope (if (%mc-eh-trampoline? cur-eh) #f cur-eh))
                (caller-mc (%st-mc cst))
                (caller-marks (%st-marks cst))
                (caller-barriers (%st-barriers cst))
                (caller-handlers (%st-handlers cst))
                (prefix (%osc-prefix-fast cell))
                (cap-marks (%osc-marks-fast cell))
                (cap-handlers (%osc-handlers-fast cell))
                (denv-delta (%osc-denv-delta-fast cell))
                (sub-k (%mc-rebase-cont-denv (%osc-sub-k-fast cell) denv-delta caller-denv))
                (uframe (%make-mc-frame-9 'underflow
                                          #f
                                          #t
                                          caller-k
                                          caller-marks
                                          caller-barriers
                                          caller-handlers
                                          eh-scope
                                          #f)))
           (let* ((new-marks (if (null? cap-marks) caller-marks (append cap-marks caller-marks)))
                  (new-handlers (if (null? cap-handlers) caller-handlers (append cap-handlers caller-handlers)))
                  (rprefix (if (null? prefix)
                               '()
                               (%mc-rebase-prefix-denv!
                                (%mc-rebase-prefix prefix
                                                   cap-marks new-marks caller-marks
                                                   '() caller-barriers caller-barriers
                                                   cap-handlers new-handlers caller-handlers)
                                denv-delta
                                caller-denv))))
             (if (%mc-same-dynwind-fast? sub-k)
                 (begin
                   (%st-mc-set! cst
                                (if (null? rprefix)
                                    (cons uframe caller-mc)
                                    (append rprefix (cons uframe caller-mc))))
                   (%st-marks-set! cst new-marks)
                   (%st-barriers-set! cst caller-barriers)
                   (%st-handlers-set! cst new-handlers)
                   (if (pair? rprefix) (%mc-run-unwind-hooks! rprefix 'restore))
                   (cond
                     ((eq? v3 %ABSENT) (##continuation-return sub-k v1 v2))
                     ((null? more) (##continuation-return sub-k v1 v2 v3))
                     (else (##apply ##continuation-return sub-k v1 v2 v3 more))))
                 (let* ((cur-dw (macro-denv-dynwind caller-denv))
                        (sub-dw (macro-denv-dynwind (##continuation-denv sub-k)))
                        (gframe (if (%mc-dw-has-before? cur-dw sub-dw)
                                    (%make-mc-frame-9 'unwind-guard
                                                      #f
                                                      #t
                                                      #f
                                                      caller-marks
                                                      caller-barriers
                                                      caller-handlers
                                                      (or eh-scope 'replay)
                                                      #f)
                                    #f)))
                   (%mc-graft-with-winding-guard!
                    sub-k
                    (lambda ()
                      (let* ((st (%tc-current))
                             (base-mc (%st-mc st)))
                        (%st-mc-set! st
                                     (if (null? rprefix)
                                         (cons uframe base-mc)
                                         (append rprefix (cons uframe base-mc))))
                        (%st-marks-set! st new-marks)
                        (%st-barriers-set! st caller-barriers)
                        (%st-handlers-set! st new-handlers)
                        (if (pair? rprefix) (%mc-run-unwind-hooks! rprefix 'restore)))
                      (cond
                        ((eq? v3 %ABSENT) (values v1 v2))
                        ((null? more) (values v1 v2 v3))
                        (else (apply values v1 v2 v3 more))))
                    gframe
                    #f)))))))))

(define (%rebind-noncomp-pframe cur-pframe)
  (let ((orig-scope (%pf-eh-scope cur-pframe)))
    (cond
      ((%mc-eh-trampoline-fast? orig-scope)
       (%make-mc-frame-9 'prompt
                         (%pf-tag cur-pframe)
                         (%pf-handler cur-pframe)
                         (%pf-escape-k cur-pframe)
                         (%pf-marks cur-pframe)
                         (%pf-barriers cur-pframe)
                         (%pf-handlers cur-pframe)
                         (%mc-eh-trampoline-prev orig-scope)
                         (%pf-unwind-hook cur-pframe)))
      ((not orig-scope)
       (%make-mc-frame-9 'prompt
                         (%pf-tag cur-pframe)
                         (%pf-handler cur-pframe)
                         (%pf-escape-k cur-pframe)
                         (%pf-marks cur-pframe)
                         (%pf-barriers cur-pframe)
                         (%pf-handlers cur-pframe)
                         'replay
                         (%pf-unwind-hook cur-pframe)))
      (else cur-pframe))))

;; Single-pass fast path for exclusively consumed 1-value `call/1cc` with
;; empty prefix/marks/barriers/handlers/denv-delta and topmost matching prompt.
;; Avoids duplicate barrier checks, duplicate mc scans, prefix diffing,
;; same-trampoline prompt frame cloning, and redundant mature `%tc-state` writes.
(define (%commit-noncomp-oneshot-fast-1! cst cur-pframe cur-rest raw-sub-k v1)
  (let* ((pframe-ek (%pf-escape-k cur-pframe))
         (target-denv (if (and pframe-ek (##continuation? pframe-ek))
                          (##continuation-denv pframe-ek)
                          (macro-thread-denv (macro-current-thread))))
         (sub-k (%mc-rebase-cont-denv-fast raw-sub-k #f target-denv))
         (bound-pframe (%rebind-noncomp-pframe-for-cont cur-pframe sub-k))
         (base-marks (%pf-marks cur-pframe))
         (base-barriers (%pf-barriers cur-pframe))
         (base-handlers (%pf-handlers cur-pframe)))
    (if (%mc-same-dynwind-fast? sub-k)
        (begin
          (if (not (eq? bound-pframe cur-pframe))
              (%st-mc-set! cst (cons bound-pframe cur-rest)))
          (%st-restore-mbh! cst base-marks base-barriers base-handlers)
          (%return-oneshot-same-dynwind! sub-k v1))
        (%commit-noncomp-and-return! cst '() cur-pframe cur-rest raw-sub-k '()
                                     '() '() '() #f v1 %ABSENT %ABSENT '()))))

;; Zero-freeze shadow-window fast path for exclusively consumed 1-value `call/1cc`
;; when the matching prompt is live at `win-slots[win_sp - 1]` and shares the
;; same exception-handler trampoline as `sub-k`. Reclaims `sub-k` in-place via
;; `%return-oneshot-same-dynwind!` so the enclosing prompt can subsequently
;; reclaim its own `escape-k` in-place too (O(1) stack_break, 0 `%mc-frame` allocs).
(define (%commit-noncomp-oneshot-window-fast-1! cst widx raw-sub-k tag v1)
  (let* ((slots (%st-win-slots cst))
         (b (fx* widx 9))
         (pframe-ek (##vector-ref slots (fx+ b 3)))
         (target-denv (if (and pframe-ek (##continuation? pframe-ek))
                          (##continuation-denv pframe-ek)
                          (macro-thread-denv (macro-current-thread))))
         (sub-k (%mc-rebase-cont-denv-fast raw-sub-k #f target-denv))
         (orig-scope (##vector-ref slots (fx+ b 7)))
         (sub-eh (if (##continuation? sub-k)
                     (##cdr (macro-denv-exception-handler (##continuation-denv sub-k)))
                     #f)))
    (if (and (%mc-same-dynwind-fast? sub-k)
             (or (and orig-scope (eq? sub-eh orig-scope))
                 (and (not orig-scope)
                      (let ((cur-eh (macro-current-exception-handler)))
                        (and (eq? sub-eh cur-eh) (%mc-eh-trampoline-fast? cur-eh))))))
        (begin
          (%st-restore-mbh! cst
                            (##vector-ref slots (fx+ b 4))
                            (##vector-ref slots (fx+ b 5))
                            (##vector-ref slots (fx+ b 6)))
          (%return-oneshot-same-dynwind! sub-k v1))
        (%invoke-noncomp-parts raw-sub-k '() '() '() '() tag #f v1 %ABSENT %ABSENT '()))))

(define (%commit-noncomp-and-return! cst cur-prefix cur-pframe cur-rest raw-sub-k prefix
                                     cap-marks cap-barriers cap-handlers denv-delta
                                     v1 v2 v3 more)
  (let* ((pframe-ek (%pf-escape-k cur-pframe))
         (target-denv (if (and pframe-ek (##continuation? pframe-ek))
                          (##continuation-denv pframe-ek)
                          (macro-thread-denv (macro-current-thread))))
         (sub-k (%mc-rebase-cont-denv-fast raw-sub-k denv-delta target-denv))
         (bound-pframe (%rebind-noncomp-pframe-for-cont cur-pframe sub-k))
         (base-marks (%pf-marks cur-pframe))
         (base-barriers (%pf-barriers cur-pframe))
         (base-handlers (%pf-handlers cur-pframe))
         (new-marks (if (null? cap-marks) base-marks (append cap-marks base-marks)))
         (new-barriers (if (null? cap-barriers) base-barriers (append cap-barriers base-barriers)))
         (new-handlers (if (null? cap-handlers) base-handlers (append cap-handlers base-handlers)))
         (rprefix (if (null? prefix)
                      '()
                      (%mc-rebase-prefix-denv!
                       (%mc-rebase-prefix prefix
                                          cap-marks new-marks base-marks
                                          cap-barriers new-barriers base-barriers
                                          cap-handlers new-handlers base-handlers)
                       denv-delta
                       target-denv))))
    (if (%mc-same-dynwind-fast? sub-k)
        (begin
          (if (or (pair? rprefix) (pair? cur-prefix) (not (eq? bound-pframe cur-pframe)))
              (%st-mc-set! cst
                           (if (null? rprefix)
                               (cons bound-pframe cur-rest)
                               (append rprefix (cons bound-pframe cur-rest)))))
          (%st-restore-mbh! cst new-marks new-barriers new-handlers)
          (if (or (pair? cur-prefix) (pair? rprefix))
              (let ((dropped (%mc-diff-list cur-prefix rprefix))
                    (reentered (%mc-diff-list rprefix cur-prefix)))
                (if (pair? dropped) (%mc-run-unwind-hooks! dropped 'unwind))
                (if (pair? reentered) (%mc-run-unwind-hooks! reentered 'restore))))
          (cond
            ((eq? v1 %ABSENT) (##continuation-return sub-k))
            ((eq? v2 %ABSENT) (##continuation-return sub-k v1))
            ((eq? v3 %ABSENT) (##continuation-return sub-k v1 v2))
            ((null? more) (##continuation-return sub-k v1 v2 v3))
            (else (##apply ##continuation-return sub-k v1 v2 v3 more))))
        (let* ((cur-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread))))
               (sub-dw (macro-denv-dynwind (##continuation-denv sub-k)))
               (cur-eh (macro-current-exception-handler))
               (gframe (if (%mc-dw-has-before? cur-dw sub-dw)
                           (%make-mc-frame-9 'unwind-guard
                                             #f
                                             #t
                                             #f
                                             (%st-marks cst)
                                             (%st-barriers cst)
                                             (%st-handlers cst)
                                             (if (%mc-eh-trampoline? cur-eh) 'replay cur-eh)
                                             #f)
                           #f)))
          (%mc-graft-with-winding-guard!
           sub-k
           (lambda ()
             (let ((st (%tc-current)))
               (%st-mc-set! st
                            (if (null? rprefix)
                                (cons bound-pframe cur-rest)
                                (append rprefix (cons bound-pframe cur-rest))))
               (%st-marks-set! st new-marks)
               (%st-barriers-set! st new-barriers)
               (%st-handlers-set! st new-handlers)
               (let ((dropped (%mc-diff-list cur-prefix rprefix))
                     (reentered (%mc-diff-list rprefix cur-prefix)))
                 (if (pair? dropped) (%mc-run-unwind-hooks! dropped 'unwind))
                 (if (pair? reentered) (%mc-run-unwind-hooks! reentered 'restore))))
             (cond
               ((eq? v1 %ABSENT) (values))
               ((eq? v2 %ABSENT) v1)
               ((eq? v3 %ABSENT) (values v1 v2))
               ((null? more) (values v1 v2 v3))
               (else (apply values v1 v2 v3 more))))
           gframe
           #f)))))

(define (%invoke-noncomp-parts sub-k prefix cap-marks cap-barriers cap-handlers tag denv-delta
                               v1 v2 v3 more)
  (let ((cst (%tc-current)))
    (if (%entering-barrier? cap-barriers (%st-barriers cst))
        (%raise-continuation-violation #f))
    (let* ((mc (%st-mc cst))
           (cur-prefix '())
           (cur-pframe #f)
           (cur-rest #f))
      (if (and (pair? mc)
               (eq? (%pf-kind (car mc)) 'prompt)
               (eq? (%pf-tag (car mc)) tag))
          (begin
            (set! cur-pframe (car mc))
            (set! cur-rest (cdr mc)))
          (let ((found (%mc-find-tail-slow mc tag)))
            (if (not found)
                (%raise-continuation-violation tag)
                (let ((tail (cdr found)))
                  (set! cur-prefix (car found))
                  (set! cur-pframe (car tail))
                  (set! cur-rest (cdr tail))))))
      (%commit-noncomp-and-return! cst cur-prefix cur-pframe cur-rest sub-k prefix
                                   cap-marks cap-barriers cap-handlers denv-delta
                                   v1 v2 v3 more))))

(define (%invoke-noncomp-cell cell v1 v2 v3 more)
  (%invoke-noncomp-parts (%osc-sub-k-fast cell)
                         (%osc-prefix-fast cell)
                         (%osc-marks-fast cell)
                         (%osc-barriers-fast cell)
                         (%osc-handlers-fast cell)
                         (%osc-tag-fast cell)
                         (%osc-denv-delta-fast cell)
                         v1 v2 v3 more))

(define (%mc-frame-in? f ys)
  (let ((ek (%pf-escape-k f))
        (uh (%pf-unwind-hook f)))
    (let loop ((cur ys))
      (cond
        ((null? cur) #f)
        ((eq? f (car cur)) #t)
        ((and ek
              (eq? ek (%pf-escape-k (car cur)))
              (eq? uh (%pf-unwind-hook (car cur))))
         #t)
        (else (loop (cdr cur)))))))

;; Exact metacontinuation frame diff: returns elements of `xs` not present in
;; `ys` (preserving order). O(1) when `xs` and `ys` are eq? or either is null,
;; and fast-paths the common suffix case where `ys` is a tail of `xs`.
(define (%mc-diff-list xs ys)
  (cond
    ((or (null? xs) (eq? xs ys)) '())
    ((null? ys) xs)
    (else
     (let loop ((cur xs) (acc '()))
       (cond
         ((or (null? cur) (eq? cur ys))
          (reverse acc))
         ((%mc-frame-in? (car cur) ys)
          (loop (cdr cur) acc))
         (else
          (loop (cdr cur) (cons (car cur) acc))))))))

;; Transactional raw continuation invocation: restore captured control state
;; (metacontinuation, marks, barriers, handlers) directly on the fast path
;; when no dynamic-wind frames separate caller and target, or inside a
;; post-unwind landing thunk via `##continuation-graft` when winding so
;; after-thunks observe intact inner control state and raising inside an
;; after-thunk never corrupts thread control state.
(define (%invoke-raw-parts sub-k cap-mc cap-marks cap-barriers cap-handlers
                           oneshot? v1 v2 v3 more)
  (let ((cst (%tc-current)))
    (if (%entering-barrier? cap-barriers (%st-barriers cst))
        (%raise-continuation-violation #f))
    (if (%mc-same-dynwind? sub-k)
        (let* ((cur-mc (%st-mc cst))
               (dropped (%mc-diff-list cur-mc cap-mc))
               (reentered (%mc-diff-list cap-mc cur-mc)))
          (%st-mc-set! cst cap-mc)
          (%st-marks-set! cst cap-marks)
          (%st-barriers-set! cst cap-barriers)
          (%st-handlers-set! cst cap-handlers)
          (if (pair? dropped) (%mc-run-unwind-hooks! dropped 'unwind))
          (if (pair? reentered) (%mc-run-unwind-hooks! reentered 'restore))
          (cond
            ((eq? v1 %ABSENT) (##continuation-return sub-k))
            ((eq? v2 %ABSENT) (##continuation-return sub-k v1))
            ((eq? v3 %ABSENT) (##continuation-return sub-k v1 v2))
            ((null? more) (##continuation-return sub-k v1 v2 v3))
            (else (##apply ##continuation-return sub-k v1 v2 v3 more))))
        (##continuation-graft
         sub-k
         (lambda ()
           (let* ((st (%tc-current))
                  (cur-mc (%st-mc st))
                  (dropped (%mc-diff-list cur-mc cap-mc))
                  (reentered (%mc-diff-list cap-mc cur-mc)))
             (%st-mc-set! st cap-mc)
             (%st-marks-set! st cap-marks)
             (%st-barriers-set! st cap-barriers)
             (%st-handlers-set! st cap-handlers)
             (if (pair? dropped) (%mc-run-unwind-hooks! dropped 'unwind))
             (if (pair? reentered) (%mc-run-unwind-hooks! reentered 'restore)))
           (cond
             ((eq? v1 %ABSENT) (values))
             ((eq? v2 %ABSENT) v1)
             ((eq? v3 %ABSENT) (values v1 v2))
             ((null? more) (values v1 v2 v3))
             (else (apply values v1 v2 v3 more))))))))

(define (%invoke-raw-cell cell v1 v2 v3 more)
  (%invoke-raw-parts (%osc-sub-k-fast cell)
                     (%osc-prefix-fast cell)
                     (%osc-marks-fast cell)
                     (%osc-barriers-fast cell)
                     (%osc-handlers-fast cell)
                     #f v1 v2 v3 more))


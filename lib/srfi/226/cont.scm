;;;============================================================================

;;; File: "cont.scm"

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
         (eh-scope (if (%mc-eh-trampoline-fast? cur-eh) #f cur-eh))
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
    (if (%mc-same-dynwind-fast? sub-k)
        (begin
          (%st-mc-set! cst (cons uframe caller-mc))
          (##continuation-return sub-k v1))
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
          (##continuation-return sub-k v1))
        (%commit-noncomp-and-return! cst '() cur-pframe cur-rest raw-sub-k '()
                                     '() '() '() #f v1 %ABSENT %ABSENT '()))))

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
        (error "continuation invocation blocked by continuation barrier"))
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
                (error "non-composable continuation: target prompt not active" tag)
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
        (error "continuation invocation blocked by continuation barrier"))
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

;; Multi-shot composable & non-composable closures (sole free variable: `cell`)
(define (%make-composable-closure cell)
  (lambda (#!optional (v1 %ABSENT) (v2 %ABSENT) (v3 %ABSENT) #!rest more)
    (%invoke-composable-cell cell v1 v2 v3 more)))

(define (%make-noncomp-closure cell)
  (lambda (#!optional (v1 %ABSENT) (v2 %ABSENT) (v3 %ABSENT) #!rest more)
    (%invoke-noncomp-cell cell v1 v2 v3 more)))

;; Zero-closure <=4-arg capture receivers for composable / non-composable capture
(define (%capture-composable-cont! sub-k proc cell-template)
  (let ((cell (%make-one-shot-cell-9
               %CONT-MULTISHOT-COW
               'composable
               sub-k
               (%osc-prefix-fast cell-template)
               (%osc-marks-fast cell-template)
               '()
               (%osc-handlers-fast cell-template)
               #f
               (%osc-denv-delta-fast cell-template))))
    (proc (let () (declare (inlining-limit 0)) (%make-composable-closure cell)))))

(define (%capture-composable-fast! sub-k proc)
  (let ((cell (%make-one-shot-cell-9 %CONT-MULTISHOT-COW 'composable sub-k '() '() '() '() #f #f)))
    (proc (let () (declare (inlining-limit 0)) (%make-composable-closure cell)))))

(define (%capture-noncomp-cont! sub-k proc cell-template)
  (let ((cell (%make-one-shot-cell-9
               %CONT-MULTISHOT-COW
               'noncomp
               sub-k
               (%osc-prefix-fast cell-template)
               (%osc-marks-fast cell-template)
               (%osc-barriers-fast cell-template)
               (%osc-handlers-fast cell-template)
               (%osc-tag-fast cell-template)
               (%osc-denv-delta-fast cell-template))))
    (proc (let () (declare (inlining-limit 0)) (%make-noncomp-closure cell)))))

(define (call-with-composable-continuation proc
                                           #!optional
                                           (tag %default-prompt-tag))
  (if (not (procedure? proc))
      (error "call-with-composable-continuation: expected procedure" proc))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "call-with-composable-continuation: expected continuation-prompt-tag" tag))
  (let* ((st (%tc-fast))
         (mc (%st-mc st))
         (prefix '())
         (pframe #f))
    (if (and (pair? mc)
             (eq? (%pf-kind (car mc)) 'prompt)
             (eq? (%pf-tag (car mc)) tag))
        (set! pframe (car mc))
        (let ((found (%mc-find-tail-slow mc tag)))
          (if (not found)
              (error "call-with-composable-continuation: no prompt found for tag" tag))
          (set! prefix (car found))
          (set! pframe (cadr found))))
    (if (%barrier-between? (%st-barriers st) (%pf-barriers pframe))
        (error "call-with-composable-continuation: cannot capture across continuation barrier" tag))
    (%freeze-mc-frame-fast! pframe)
    (let* ((prompt-ek (%pf-escape-k pframe))
           (prompt-denv (and prompt-ek (##continuation? prompt-ek) (##continuation-denv prompt-ek)))
           (sub-delta (%mc-denv-relativize-fast (macro-thread-denv (macro-current-thread)) prompt-denv))
           (denv-delta (if (null? prefix)
                           sub-delta
                           (%mc-pack-denv-delta sub-delta
                                                (%mc-relativize-prefix-denv prefix prompt-denv))))
           (rel-prefix
            (if (pair? prefix)
                (%mc-relativize-prefix prefix
                                       (%pf-marks pframe)
                                       (%pf-barriers pframe)
                                       (%pf-handlers pframe))
                '()))
           (cap-marks (%list-prefix-until-fast (%st-marks st) (%pf-marks pframe)))
           (cap-handlers (%list-prefix-until-fast (%st-handlers st) (%pf-handlers pframe))))
      (if (and (null? rel-prefix) (null? cap-marks) (null? cap-handlers) (not denv-delta))
          (##continuation-capture %capture-composable-fast! proc)
          (let ((tmpl (%make-one-shot-cell-9 %CONT-MULTISHOT-COW 'composable #f
                                             rel-prefix cap-marks '() cap-handlers #f denv-delta)))
            (##continuation-capture %capture-composable-cont! proc tmpl))))))

(define (call-with-non-composable-continuation proc
                                               #!optional
                                               (tag %default-prompt-tag))
  (if (not (procedure? proc))
      (error "call-with-non-composable-continuation: expected procedure" proc))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "call-with-non-composable-continuation: expected continuation-prompt-tag" tag))
  (let* ((st (%tc-fast))
         (mc (%st-mc st))
         (prefix '())
         (pframe #f))
    (if (and (pair? mc)
             (eq? (%pf-kind (car mc)) 'prompt)
             (eq? (%pf-tag (car mc)) tag))
        (set! pframe (car mc))
        (let ((found (%mc-find-tail-slow mc tag)))
          (if (not found)
              (error "call-with-non-composable-continuation: no prompt found for tag" tag))
          (set! prefix (car found))
          (set! pframe (cadr found))))
    (%freeze-mc-frame-fast! pframe)
    (let* ((prompt-ek (%pf-escape-k pframe))
           (prompt-denv (and prompt-ek (##continuation? prompt-ek) (##continuation-denv prompt-ek)))
           (sub-delta (%mc-denv-relativize-fast (macro-thread-denv (macro-current-thread)) prompt-denv))
           (denv-delta (if (null? prefix)
                           sub-delta
                           (%mc-pack-denv-delta sub-delta
                                                (%mc-relativize-prefix-denv prefix prompt-denv))))
           (rel-prefix
            (if (pair? prefix)
                (%mc-relativize-prefix prefix
                                       (%pf-marks pframe)
                                       (%pf-barriers pframe)
                                       (%pf-handlers pframe))
                '()))
           (cap-marks (%list-prefix-until-fast (%st-marks st) (%pf-marks pframe)))
           (cap-barriers (%list-prefix-until-fast (%st-barriers st) (%pf-barriers pframe)))
           (cap-handlers (%list-prefix-until-fast (%st-handlers st) (%pf-handlers pframe)))
           (tmpl (%make-one-shot-cell-9 %CONT-MULTISHOT-COW 'noncomp #f
                                        rel-prefix cap-marks cap-barriers cap-handlers tag denv-delta)))
      (##continuation-capture %capture-noncomp-cont! proc tmpl))))

;;;----------------------------------------------------------------------------
;;; Lock-Free Atomic One-Shot Continuations & Unforgeable Closure-Code Identity

(define (%invoke-one-shot-cell cell self v1 v2 v3 more)
  (let ((st0 (%osc-load-state cell)))
    (cond
      ((fx= st0 %CONT-ONE-SHOT-CONSUMED)
       (raise (make-consumed-continuation-error "one-shot continuation already consumed" self)))
      ((fx= st0 %CONT-MULTISHOT-COW)
       ;; Promoted multi-shot continuation: never clear shared cell slots!
       (let ((kind (%osc-kind-fast cell)))
         (cond
           ((eq? kind 'composable)
            (if (eq? v2 %ABSENT)
                (##continuation-capture %composable-replay-1! cell v1)
                (%invoke-composable-cell cell v1 v2 v3 more)))
           ((eq? kind 'noncomp)
            (%invoke-noncomp-cell cell v1 v2 v3 more))
           (else
            (%invoke-raw-cell cell v1 v2 v3 more)))))
      (else
       ;; Pre-validate barrier and target prompt BEFORE atomic consumption so a
       ;; rejected invocation never destructively consumes a live one-shot cell.
       (let ((kind (%osc-kind-fast cell))
             (fast-cst #f)
             (fast-pframe #f)
             (fast-rest #f))
         (cond
           ((eq? kind 'noncomp)
            (let ((cst (%tc-fast))
                  (barriers (%osc-barriers-fast cell)))
              (if (and (pair? barriers) (%entering-barrier? barriers (%st-barriers cst)))
                  (error "continuation invocation blocked by continuation barrier"))
              (let ((mc (%st-mc cst))
                    (tag (%osc-tag-fast cell)))
                (if (and (pair? mc)
                         (eq? (%pf-kind (car mc)) 'prompt)
                         (eq? (%pf-tag (car mc)) tag))
                    (begin
                      (set! fast-cst cst)
                      (set! fast-pframe (car mc))
                      (set! fast-rest (cdr mc)))
                    (if (not (%mc-find-tail-slow mc tag))
                        (error "non-composable continuation: target prompt not active" tag))))))
           ((eq? kind 'raw)
            (let ((cst (%tc-current))
                  (barriers (%osc-barriers-fast cell)))
              (if (and (pair? barriers) (%entering-barrier? barriers (%st-barriers cst)))
                  (error "continuation invocation blocked by continuation barrier")))))
         (let ((prev (%osc-cas-state! cell %CONT-ONE-SHOT-LIVE %CONT-ONE-SHOT-CONSUMED)))
           (cond
             ((fx= prev %CONT-ONE-SHOT-LIVE)
              ;; Exclusive one-shot winner: extract locals and immediately clear cell
              ;; slots so retaining the consumed closure leaks zero stack frames/marks.
              (let ((sub-k (%osc-sub-k-fast cell))
                    (prefix (%osc-prefix-fast cell))
                    (marks (%osc-marks-fast cell))
                    (barriers (%osc-barriers-fast cell))
                    (handlers (%osc-handlers-fast cell))
                    (tag (%osc-tag-fast cell))
                    (denv-delta (%osc-denv-delta-fast cell)))
                (%osc-clear-consumed! cell)
                (cond
                  ((eq? kind 'composable)
                   (if (and (null? prefix) (null? marks) (null? handlers) (not denv-delta)
                            (not (eq? v1 %ABSENT)) (eq? v2 %ABSENT))
                       (##continuation-capture %composable-oneshot-replay-1! sub-k v1)
                       (%invoke-composable-parts sub-k prefix marks handlers denv-delta v1 v2 v3 more)))
                  ((eq? kind 'noncomp)
                   (if (and fast-pframe
                            (null? prefix) (null? marks) (null? barriers) (null? handlers)
                            (not denv-delta)
                            (not (eq? v1 %ABSENT)) (eq? v2 %ABSENT))
                       (%commit-noncomp-oneshot-fast-1! fast-cst fast-pframe fast-rest sub-k v1)
                       (%invoke-noncomp-parts sub-k prefix marks barriers handlers tag denv-delta v1 v2 v3 more)))
                  (else
                   (%invoke-raw-parts sub-k prefix marks barriers handlers #t v1 v2 v3 more)))))
             ((fx= prev %CONT-MULTISHOT-COW)
              ;; Promoted multi-shot continuation: never clear shared cell slots!
              (cond
                ((eq? kind 'composable)
                 (%invoke-composable-cell cell v1 v2 v3 more))
                ((eq? kind 'noncomp)
                 (%invoke-noncomp-cell cell v1 v2 v3 more))
                (else
                 (%invoke-raw-cell cell v1 v2 v3 more))))
             (else
              (raise (make-consumed-continuation-error "one-shot continuation already consumed" self))))))))))

(define (%make-one-shot-closure cell)
  (letrec ((self
            (lambda (#!optional (v1 %ABSENT) (v2 %ABSENT) (v3 %ABSENT) #!rest more)
              (%invoke-one-shot-cell cell self v1 v2 v3 more))))
    self))

(define (%init-one-shot-closure-code)
  (let ()
    (declare (inlining-limit 0))
    (##closure-code
     (%make-one-shot-closure
      (%make-one-shot-cell 0 'raw #f '() '() '() '() #f)))))

(define (%init-composable-closure-code)
  (let ()
    (declare (inlining-limit 0))
    (##closure-code
     (%make-composable-closure
      (%make-one-shot-cell 2 'composable #f '() '() '() '() #f)))))

(define (%init-noncomp-closure-code)
  (let ()
    (declare (inlining-limit 0))
    (##closure-code
     (%make-noncomp-closure
      (%make-one-shot-cell 2 'noncomp #f '() '() '() '() #f)))))

(define %one-shot-closure-code   (%init-one-shot-closure-code))
(define %composable-closure-code (%init-composable-closure-code))
(define %noncomp-closure-code    (%init-noncomp-closure-code))

(define (%extract-one-shot-cell obj)
  (if (and (##closure? obj)
           (##eq? (##closure-code obj) %one-shot-closure-code))
      (let ((c (##closure-ref obj 1)))
        (if (%one-shot-cell? c)
            c
            (and (fx> (##closure-length obj) 2)
                 (let ((c2 (##closure-ref obj 2)))
                   (if (%one-shot-cell? c2) c2 #f)))))
      #f))

;; O(1) lock-free cell extraction for ANY SRFI-226 continuation closure
;; (one-shot, composable, or non-composable) used by `continuation-marks`.
(define (%extract-any-cont-cell obj)
  (if (##closure? obj)
      (let ((code (##closure-code obj)))
        (if (or (##eq? code %one-shot-closure-code)
                (##eq? code %composable-closure-code)
                (##eq? code %noncomp-closure-code))
            (let ((c (##closure-ref obj 1)))
              (if (%one-shot-cell? c)
                  c
                  (and (fx> (##closure-length obj) 2)
                       (let ((c2 (##closure-ref obj 2)))
                         (if (%one-shot-cell? c2) c2 #f)))))
            #f))
      #f))

(define (one-shot-continuation? obj)
  (if (%extract-one-shot-cell-fast obj) #t #f))

(define (one-shot-composable-continuation? obj)
  (let ((c (%extract-one-shot-cell-fast obj)))
    (and c (eq? (%osc-kind-fast c) 'composable))))

(define (one-shot-non-composable-continuation? obj)
  (let ((c (%extract-one-shot-cell-fast obj)))
    (and c (not (eq? (%osc-kind-fast c) 'composable)))))

(define (one-shot-continuation-state obj)
  (let ((c (%extract-one-shot-cell-fast obj)))
    (if (not c)
        #f
        (let ((st (%osc-load-state c)))
          (cond
            ((fx= st %CONT-ONE-SHOT-LIVE)     'live)
            ((fx= st %CONT-ONE-SHOT-CONSUMED) 'consumed)
            ((fx= st %CONT-MULTISHOT-COW)     'promoted)
            (else #f))))))

(define (one-shot-continuation-consumed? obj)
  (let ((c (%extract-one-shot-cell-fast obj)))
    (if c
        (fx= (%osc-load-state c) %CONT-ONE-SHOT-CONSUMED)
        #f)))

(define (one-shot-continuation-promoted? obj)
  (let ((c (%extract-one-shot-cell-fast obj)))
    (if c
        (fx= (%osc-load-state c) %CONT-MULTISHOT-COW)
        #f)))

(define (promote-one-shot-continuation! obj)
  (let ((c (%extract-one-shot-cell-fast obj)))
    (if (not c)
        (error "promote-one-shot-continuation!: not a one-shot continuation" obj)
        (let ((prev (%osc-cas-state! c %CONT-ONE-SHOT-LIVE %CONT-MULTISHOT-COW)))
          (cond
            ((fx= prev %CONT-ONE-SHOT-LIVE) #t)
            ((fx= prev %CONT-MULTISHOT-COW) #t)
            (else
             (raise (make-consumed-continuation-error
                     "cannot promote consumed one-shot continuation"
                     obj))))))))

;; Zero-closure <=4-arg capture receivers for one-shot continuations
(define (%capture-1cc-raw! sub-k proc cell-template)
  (let ((cell (%make-one-shot-cell-9
               %CONT-ONE-SHOT-LIVE
               'raw
               sub-k
               (%osc-prefix-fast cell-template)
               (%osc-marks-fast cell-template)
               (%osc-barriers-fast cell-template)
               (%osc-handlers-fast cell-template)
               #f
               #f)))
    (proc (let () (declare (inlining-limit 0)) (%make-one-shot-closure cell)))))

(define (%capture-1cc-noncomp! sub-k proc cell-template)
  (let ((cell (%make-one-shot-cell-9
               %CONT-ONE-SHOT-LIVE
               'noncomp
               sub-k
               (%osc-prefix-fast cell-template)
               (%osc-marks-fast cell-template)
               (%osc-barriers-fast cell-template)
               (%osc-handlers-fast cell-template)
               (%osc-tag-fast cell-template)
               (%osc-denv-delta-fast cell-template))))
    (proc (let () (declare (inlining-limit 0)) (%make-one-shot-closure cell)))))

(define (%capture-1cc-noncomp-fast! sub-k proc tag)
  (let ((cell (%make-one-shot-cell-9 %CONT-ONE-SHOT-LIVE 'noncomp sub-k '() '() '() '() tag #f)))
    (proc (let () (declare (inlining-limit 0)) (%make-one-shot-closure cell)))))

(define (%capture-1shot-comp-fast! sub-k proc)
  (let ((cell (%make-one-shot-cell-9 %CONT-ONE-SHOT-LIVE 'composable sub-k '() '() '() '() #f #f)))
    (proc (let () (declare (inlining-limit 0)) (%make-one-shot-closure cell)))))

(define (%capture-1shot-comp! sub-k proc cell-template)
  (let ((cell (%make-one-shot-cell-9
               %CONT-ONE-SHOT-LIVE
               'composable
               sub-k
               (%osc-prefix-fast cell-template)
               (%osc-marks-fast cell-template)
               '()
               (%osc-handlers-fast cell-template)
               #f
               (%osc-denv-delta-fast cell-template))))
    (proc (let () (declare (inlining-limit 0)) (%make-one-shot-closure cell)))))

(define (call/1cc proc #!optional (tag %default-prompt-tag))
  (if (not (procedure? proc))
      (error "call/1cc: expected procedure" proc))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "call/1cc: expected continuation-prompt-tag" tag))
  (let* ((st (%tc-fast))
         (mc (%st-mc st)))
    (if (and (pair? mc)
             (eq? (%pf-kind (car mc)) 'prompt)
             (eq? (%pf-tag (car mc)) tag))
        (let* ((pframe (car mc))
               (prompt-ek (%pf-escape-k pframe))
               (prompt-denv (and prompt-ek (##continuation? prompt-ek) (##continuation-denv prompt-ek)))
               (denv-delta (%mc-denv-relativize-fast (macro-thread-denv (macro-current-thread)) prompt-denv))
               (cap-marks (%list-prefix-until-fast (%st-marks st) (%pf-marks pframe)))
               (cap-barriers (%list-prefix-until-fast (%st-barriers st) (%pf-barriers pframe)))
               (cap-handlers (%list-prefix-until-fast (%st-handlers st) (%pf-handlers pframe))))
          (%freeze-mc-frame-fast! pframe)
          (if (and (null? cap-marks) (null? cap-barriers) (null? cap-handlers) (not denv-delta))
              (##continuation-capture %capture-1cc-noncomp-fast! proc tag)
              (let ((tmpl (%make-one-shot-cell-9 %CONT-ONE-SHOT-LIVE 'noncomp #f
                                                 '() cap-marks cap-barriers cap-handlers tag denv-delta)))
                (##continuation-capture %capture-1cc-noncomp! proc tmpl))))
        (let ((found (%mc-find-tail-slow mc tag)))
          (if found
              (let* ((prefix (car found))
                     (pframe (cadr found)))
                (%freeze-mc-frame-fast! pframe)
                (let* ((prompt-ek (%pf-escape-k pframe))
                       (prompt-denv (and prompt-ek (##continuation? prompt-ek) (##continuation-denv prompt-ek)))
                       (sub-delta (%mc-denv-relativize-fast (macro-thread-denv (macro-current-thread)) prompt-denv))
                       (denv-delta (if (null? prefix)
                                       sub-delta
                                       (%mc-pack-denv-delta sub-delta
                                                            (%mc-relativize-prefix-denv prefix prompt-denv))))
                       (rel-prefix
                        (if (pair? prefix)
                            (%mc-relativize-prefix prefix
                                                   (%pf-marks pframe)
                                                   (%pf-barriers pframe)
                                                   (%pf-handlers pframe))
                            '()))
                       (cap-marks (%list-prefix-until-fast (%st-marks st) (%pf-marks pframe)))
                       (cap-barriers (%list-prefix-until-fast (%st-barriers st) (%pf-barriers pframe)))
                       (cap-handlers (%list-prefix-until-fast (%st-handlers st) (%pf-handlers pframe)))
                       (tmpl (%make-one-shot-cell-9 %CONT-ONE-SHOT-LIVE 'noncomp #f
                                                    rel-prefix cap-marks cap-barriers cap-handlers tag denv-delta)))
                  (##continuation-capture %capture-1cc-noncomp! proc tmpl)))
              (begin
                (if (pair? mc) (%freeze-mc-prefix! mc))
                (let ((tmpl (%make-one-shot-cell-9 %CONT-ONE-SHOT-LIVE 'raw #f
                                                   mc (%st-marks st) (%st-barriers st)
                                                   (%st-handlers st) #f #f)))
                  (##continuation-capture %capture-1cc-raw! proc tmpl))))))))

(define (call-with-one-shot-non-composable-continuation proc
                                                        #!optional
                                                        (tag %default-prompt-tag))
  (if (not (procedure? proc))
      (error "call-with-one-shot-non-composable-continuation: expected procedure" proc))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "call-with-one-shot-non-composable-continuation: expected continuation-prompt-tag" tag))
  (if (not (eq? tag %default-prompt-tag))
      (let* ((st (%tc-fast))
             (mc (%st-mc st)))
        (if (not (or (and (pair? mc)
                          (eq? (%pf-kind (car mc)) 'prompt)
                          (eq? (%pf-tag (car mc)) tag))
                     (%mc-find-tail-slow mc tag)))
            (error "call-with-one-shot-non-composable-continuation: no prompt found for tag" tag))))
  (call/1cc proc tag))

(define (call-with-one-shot-composable-continuation proc
                                                    #!optional
                                                    (tag %default-prompt-tag))
  (if (not (procedure? proc))
      (error "call-with-one-shot-composable-continuation: expected procedure" proc))
  (if (not (or (eq? tag %default-prompt-tag) (continuation-prompt-tag? tag)))
      (error "call-with-one-shot-composable-continuation: expected continuation-prompt-tag" tag))
  (let* ((st (%tc-fast))
         (mc (%st-mc st))
         (prefix '())
         (pframe #f))
    (if (and (pair? mc)
             (eq? (%pf-kind (car mc)) 'prompt)
             (eq? (%pf-tag (car mc)) tag))
        (set! pframe (car mc))
        (let ((found (%mc-find-tail-slow mc tag)))
          (if (not found)
              (error "call-with-one-shot-composable-continuation: no prompt found for tag" tag))
          (set! prefix (car found))
          (set! pframe (cadr found))))
    (if (%barrier-between? (%st-barriers st) (%pf-barriers pframe))
        (error "call-with-one-shot-composable-continuation: cannot capture across continuation barrier" tag))
    (%freeze-mc-frame-fast! pframe)
    (let* ((prompt-ek (%pf-escape-k pframe))
           (prompt-denv (and prompt-ek (##continuation? prompt-ek) (##continuation-denv prompt-ek)))
           (sub-delta (%mc-denv-relativize-fast (macro-thread-denv (macro-current-thread)) prompt-denv))
           (denv-delta (if (null? prefix)
                           sub-delta
                           (%mc-pack-denv-delta sub-delta
                                                (%mc-relativize-prefix-denv prefix prompt-denv))))
           (rel-prefix
            (if (pair? prefix)
                (%mc-relativize-prefix prefix
                                       (%pf-marks pframe)
                                       (%pf-barriers pframe)
                                       (%pf-handlers pframe))
                '()))
           (cap-marks (%list-prefix-until-fast (%st-marks st) (%pf-marks pframe)))
           (cap-handlers (%list-prefix-until-fast (%st-handlers st) (%pf-handlers pframe))))
      (if (and (null? rel-prefix) (null? cap-marks) (null? cap-handlers) (not denv-delta))
          (##continuation-capture %capture-1shot-comp-fast! proc)
          (let ((tmpl (%make-one-shot-cell-9 %CONT-ONE-SHOT-LIVE 'composable #f
                                             rel-prefix cap-marks '() cap-handlers #f denv-delta)))
            (##continuation-capture %capture-1shot-comp! proc tmpl))))))

;;;----------------------------------------------------------------------------
;;; Tail-Position Continuation Evaluation (`call-in-continuation`, `call-in`, `return-to`)
;;; & Continuation Inspection (`continuation?`, `non-composable-continuation?`)

(define (continuation? obj)
  (or (if (%extract-any-cont-cell-fast obj) #t #f)
      (##continuation? obj)))

(define (non-composable-continuation? obj)
  (let ((cell (%extract-any-cont-cell-fast obj)))
    (if cell
        (not (eq? (%osc-kind-fast cell) 'composable))
        (##continuation? obj))))

;; Zero-closure <=4-arg capture receiver for empty-metadata composable
;; `call-in-continuation` / `call-in-one-shot-continuation` (0 or 1 arg).
(define (%composable-thunk-fast! caller-k raw-sub-k proc a1)
  (let* ((cst (%tc-fast))
         (caller-denv (macro-thread-denv (macro-current-thread)))
         (sub-k (%mc-rebase-cont-denv-fast raw-sub-k #f caller-denv))
         (cur-eh (##cdr (macro-denv-exception-handler caller-denv)))
         (eh-scope (if (%mc-eh-trampoline-fast? cur-eh) #f cur-eh))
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
    (if (%mc-same-dynwind-fast? sub-k)
        (begin
          (%st-mc-set! cst (cons uframe caller-mc))
          (if (eq? a1 %ABSENT)
              (##continuation-graft sub-k proc)
              (##continuation-graft sub-k proc a1)))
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
             (let ((st (%tc-current)))
               (%st-mc-set! st (cons uframe (%st-mc st)))
               (%st-marks-set! st caller-marks)
               (%st-barriers-set! st caller-barriers)
               (%st-handlers-set! st caller-handlers))
             (if (eq? a1 %ABSENT) (proc) (proc a1)))
           gframe
           #f)))))

;; Single-pass fast path for exclusively consumed empty-metadata non-composable
;; one-shot `call-in-one-shot` / `call-in-one-shot-continuation` (0 or 1 arg).
(define (%commit-noncomp-thunk-fast! cst cur-pframe cur-rest raw-sub-k proc a1)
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
          (if (eq? a1 %ABSENT)
              (##continuation-graft sub-k proc)
              (##continuation-graft sub-k proc a1)))
        (%invoke-noncomp-thunk raw-sub-k '() '() '() '() (%pf-tag cur-pframe) #f
                               (if (eq? a1 %ABSENT) proc (lambda () (proc a1)))))))

(define (%invoke-composable-thunk raw-sub-k prefix cap-marks cap-handlers denv-delta thunk)
  (if (and (null? prefix) (null? cap-marks) (null? cap-handlers) (not denv-delta))
      (##continuation-capture %composable-thunk-fast! raw-sub-k thunk %ABSENT)
      (##continuation-capture
       (lambda (caller-k)
         (let* ((cst (%tc-fast))
                (caller-denv (macro-thread-denv (macro-current-thread)))
                (sub-k (%mc-rebase-cont-denv-fast raw-sub-k denv-delta caller-denv))
                (cur-eh (##cdr (macro-denv-exception-handler caller-denv)))
                (eh-scope (if (%mc-eh-trampoline-fast? cur-eh) #f cur-eh))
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
                                          #f))
                (new-marks (if (null? cap-marks) caller-marks (append cap-marks caller-marks)))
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
                 (##continuation-graft sub-k thunk))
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
                    (thunk))
                  gframe
                  #f))))))))

(define (%invoke-noncomp-thunk raw-sub-k prefix cap-marks cap-barriers cap-handlers tag denv-delta thunk)
  (let ((cst (%tc-fast)))
    (if (and (pair? cap-barriers) (%entering-barrier? cap-barriers (%st-barriers cst)))
        (error "continuation invocation blocked by continuation barrier"))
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
                (error "non-composable continuation: target prompt not active" tag)
                (let ((tail (cdr found)))
                  (set! cur-prefix (car found))
                  (set! cur-pframe (car tail))
                  (set! cur-rest (cdr tail))))))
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
              (##continuation-graft sub-k thunk))
            (let* ((cur-denv (macro-thread-denv (macro-current-thread)))
                   (cur-dw (macro-denv-dynwind cur-denv))
                   (sub-dw (macro-denv-dynwind (##continuation-denv sub-k)))
                   (cur-eh (##cdr (macro-denv-exception-handler cur-denv)))
                   (gframe (if (%mc-dw-has-before? cur-dw sub-dw)
                               (%make-mc-frame-9 'unwind-guard
                                                 #f
                                                 #t
                                                 #f
                                                 (%st-marks cst)
                                                 (%st-barriers cst)
                                                 (%st-handlers cst)
                                                 (if (%mc-eh-trampoline-fast? cur-eh) 'replay cur-eh)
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
                   (if (or (pair? cur-prefix) (pair? rprefix))
                       (let ((dropped (%mc-diff-list cur-prefix rprefix))
                             (reentered (%mc-diff-list rprefix cur-prefix)))
                         (if (pair? dropped) (%mc-run-unwind-hooks! dropped 'unwind))
                         (if (pair? reentered) (%mc-run-unwind-hooks! reentered 'restore)))))
                 (thunk))
               gframe
               #f)))))))

(define (%invoke-raw-thunk sub-k cap-mc cap-marks cap-barriers cap-handlers thunk)
  (let ((cst (%tc-current)))
    (if (%entering-barrier? cap-barriers (%st-barriers cst))
        (error "continuation invocation blocked by continuation barrier"))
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
          (##continuation-graft sub-k thunk))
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
           (thunk))))))

(define (%call-in-one-shot-cell cell k thunk)
  (let ((st0 (%osc-load-state cell)))
    (cond
      ((fx= st0 %CONT-ONE-SHOT-CONSUMED)
       (raise (make-consumed-continuation-error "one-shot continuation already consumed" k)))
      ((fx= st0 %CONT-MULTISHOT-COW)
       (let ((kind (%osc-kind-fast cell)))
         (cond
           ((eq? kind 'composable)
            (%invoke-composable-thunk (%osc-sub-k-fast cell)
                                      (%osc-prefix-fast cell)
                                      (%osc-marks-fast cell)
                                      (%osc-handlers-fast cell)
                                      (%osc-denv-delta-fast cell)
                                      thunk))
           ((eq? kind 'noncomp)
            (%invoke-noncomp-thunk (%osc-sub-k-fast cell)
                                   (%osc-prefix-fast cell)
                                   (%osc-marks-fast cell)
                                   (%osc-barriers-fast cell)
                                   (%osc-handlers-fast cell)
                                   (%osc-tag-fast cell)
                                   (%osc-denv-delta-fast cell)
                                   thunk))
           (else
            (%invoke-raw-thunk (%osc-sub-k-fast cell)
                               (%osc-prefix-fast cell)
                               (%osc-marks-fast cell)
                               (%osc-barriers-fast cell)
                               (%osc-handlers-fast cell)
                               thunk)))))
      (else
       ;; Pre-validate barrier & target prompt BEFORE atomic consumption so a
       ;; rejected call-in-continuation never burns a live one-shot cell.
       (let ((kind (%osc-kind-fast cell)))
         (cond
           ((eq? kind 'noncomp)
            (let ((cst (%tc-current)))
              (if (%entering-barrier? (%osc-barriers-fast cell) (%st-barriers cst))
                  (error "continuation invocation blocked by continuation barrier"))
              (let ((mc (%st-mc cst))
                    (tag (%osc-tag-fast cell)))
                (if (not (or (and (pair? mc)
                                  (eq? (%pf-kind (car mc)) 'prompt)
                                  (eq? (%pf-tag (car mc)) tag))
                             (%mc-find-tail-slow mc tag)))
                    (error "non-composable continuation: target prompt not active" tag)))))
           ((eq? kind 'raw)
            (let ((cst (%tc-current)))
              (if (%entering-barrier? (%osc-barriers-fast cell) (%st-barriers cst))
                  (error "continuation invocation blocked by continuation barrier"))))))
       (let ((prev (%osc-cas-state! cell %CONT-ONE-SHOT-LIVE %CONT-ONE-SHOT-CONSUMED)))
         (cond
           ((fx= prev %CONT-ONE-SHOT-LIVE)
            (let ((kind (%osc-kind-fast cell))
                  (sub-k (%osc-sub-k-fast cell))
                  (prefix (%osc-prefix-fast cell))
                  (marks (%osc-marks-fast cell))
                  (barriers (%osc-barriers-fast cell))
                  (handlers (%osc-handlers-fast cell))
                  (tag (%osc-tag-fast cell))
                  (denv-delta (%osc-denv-delta-fast cell)))
              (%osc-clear-consumed! cell)
              (cond
                ((eq? kind 'composable)
                 (%invoke-composable-thunk sub-k prefix marks handlers denv-delta thunk))
                ((eq? kind 'noncomp)
                 (%invoke-noncomp-thunk sub-k prefix marks barriers handlers tag denv-delta thunk))
                (else
                 (%invoke-raw-thunk sub-k prefix marks barriers handlers thunk)))))
           ((fx= prev %CONT-MULTISHOT-COW)
            (let ((kind (%osc-kind-fast cell)))
              (cond
                ((eq? kind 'composable)
                 (%invoke-composable-thunk (%osc-sub-k-fast cell)
                                           (%osc-prefix-fast cell)
                                           (%osc-marks-fast cell)
                                           (%osc-handlers-fast cell)
                                           (%osc-denv-delta-fast cell)
                                           thunk))
                ((eq? kind 'noncomp)
                 (%invoke-noncomp-thunk (%osc-sub-k-fast cell)
                                        (%osc-prefix-fast cell)
                                        (%osc-marks-fast cell)
                                        (%osc-barriers-fast cell)
                                        (%osc-handlers-fast cell)
                                        (%osc-tag-fast cell)
                                        (%osc-denv-delta-fast cell)
                                        thunk))
                (else
                 (%invoke-raw-thunk (%osc-sub-k-fast cell)
                                    (%osc-prefix-fast cell)
                                    (%osc-marks-fast cell)
                                    (%osc-barriers-fast cell)
                                    (%osc-handlers-fast cell)
                                    thunk)))))
           (else
            (raise (make-consumed-continuation-error "one-shot continuation already consumed" k)))))))))

(define (%call-in-continuation-thunk k thunk)
  (let ((cell (%extract-any-cont-cell k)))
    (if cell
        (if (eq? (##closure-code k) %one-shot-closure-code)
            (%call-in-one-shot-cell cell k thunk)
            (let ((kind (%osc-kind-fast cell)))
              (cond
                ((eq? kind 'composable)
                 (%invoke-composable-thunk (%osc-sub-k-fast cell)
                                           (%osc-prefix-fast cell)
                                           (%osc-marks-fast cell)
                                           (%osc-handlers-fast cell)
                                           (%osc-denv-delta-fast cell)
                                           thunk))
                ((eq? kind 'noncomp)
                 (%invoke-noncomp-thunk (%osc-sub-k-fast cell)
                                        (%osc-prefix-fast cell)
                                        (%osc-marks-fast cell)
                                        (%osc-barriers-fast cell)
                                        (%osc-handlers-fast cell)
                                        (%osc-tag-fast cell)
                                        (%osc-denv-delta-fast cell)
                                        thunk))
                (else
                 (%invoke-raw-thunk (%osc-sub-k-fast cell)
                                    (%osc-prefix-fast cell)
                                    (%osc-marks-fast cell)
                                    (%osc-barriers-fast cell)
                                    (%osc-handlers-fast cell)
                                    thunk)))))
        (if (##continuation? k)
            (##continuation-graft k thunk)
            (error "call-in-continuation: expected continuation" k)))))

;; Single-pass zero-closure 0/1-arg fast path for `call-in-one-shot-continuation`
;; and `call-in-one-shot`. Pre-validates barrier and prompt BEFORE atomic
;; consumption (preserving SRFI One-Shot I4) and reuses the validated topmost
;; prompt frame without a second `st.mc` scan or argument-wrapper closure.
(define (%call-in-one-shot-cell-fast cell k proc a1)
  (let ((st0 (%osc-load-state cell)))
    (cond
      ((fx= st0 %CONT-ONE-SHOT-CONSUMED)
       (raise (make-consumed-continuation-error "one-shot continuation already consumed" k)))
      ((fx= st0 %CONT-MULTISHOT-COW)
       (let ((kind (%osc-kind-fast cell)))
         (cond
           ((eq? kind 'composable)
            (let ((prefix (%osc-prefix-fast cell))
                  (marks (%osc-marks-fast cell))
                  (handlers (%osc-handlers-fast cell))
                  (denv-delta (%osc-denv-delta-fast cell)))
              (if (and (null? prefix) (null? marks) (null? handlers) (not denv-delta))
                  (##continuation-capture %composable-thunk-fast! (%osc-sub-k-fast cell) proc a1)
                  (%invoke-composable-thunk (%osc-sub-k-fast cell) prefix marks handlers denv-delta
                                            (if (eq? a1 %ABSENT) proc (lambda () (proc a1)))))))
           ((eq? kind 'noncomp)
            (%invoke-noncomp-thunk (%osc-sub-k-fast cell)
                                   (%osc-prefix-fast cell)
                                   (%osc-marks-fast cell)
                                   (%osc-barriers-fast cell)
                                   (%osc-handlers-fast cell)
                                   (%osc-tag-fast cell)
                                   (%osc-denv-delta-fast cell)
                                   (if (eq? a1 %ABSENT) proc (lambda () (proc a1)))))
           (else
            (%invoke-raw-thunk (%osc-sub-k-fast cell)
                               (%osc-prefix-fast cell)
                               (%osc-marks-fast cell)
                               (%osc-barriers-fast cell)
                               (%osc-handlers-fast cell)
                               (if (eq? a1 %ABSENT) proc (lambda () (proc a1))))))))
      (else
       (let ((kind (%osc-kind-fast cell))
             (fast-cst #f)
             (fast-pframe #f)
             (fast-rest #f))
         (cond
           ((eq? kind 'noncomp)
            (let ((cst (%tc-fast))
                  (barriers (%osc-barriers-fast cell)))
              (if (and (pair? barriers) (%entering-barrier? barriers (%st-barriers cst)))
                  (error "continuation invocation blocked by continuation barrier"))
              (let ((mc (%st-mc cst))
                    (tag (%osc-tag-fast cell)))
                (if (and (pair? mc)
                         (eq? (%pf-kind (car mc)) 'prompt)
                         (eq? (%pf-tag (car mc)) tag))
                    (begin
                      (set! fast-cst cst)
                      (set! fast-pframe (car mc))
                      (set! fast-rest (cdr mc)))
                    (if (not (%mc-find-tail-slow mc tag))
                        (error "non-composable continuation: target prompt not active" tag))))))
           ((eq? kind 'raw)
            (let ((cst (%tc-fast))
                  (barriers (%osc-barriers-fast cell)))
              (if (and (pair? barriers) (%entering-barrier? barriers (%st-barriers cst)))
                  (error "continuation invocation blocked by continuation barrier")))))
         (let ((prev (%osc-cas-state! cell %CONT-ONE-SHOT-LIVE %CONT-ONE-SHOT-CONSUMED)))
           (cond
             ((fx= prev %CONT-ONE-SHOT-LIVE)
              (let ((sub-k (%osc-sub-k-fast cell))
                    (prefix (%osc-prefix-fast cell))
                    (marks (%osc-marks-fast cell))
                    (barriers (%osc-barriers-fast cell))
                    (handlers (%osc-handlers-fast cell))
                    (tag (%osc-tag-fast cell))
                    (denv-delta (%osc-denv-delta-fast cell)))
                (%osc-clear-consumed! cell)
                (cond
                  ((eq? kind 'composable)
                   (if (and (null? prefix) (null? marks) (null? handlers) (not denv-delta))
                       (##continuation-capture %composable-thunk-fast! sub-k proc a1)
                       (%invoke-composable-thunk sub-k prefix marks handlers denv-delta
                                                 (if (eq? a1 %ABSENT) proc (lambda () (proc a1))))))
                  ((eq? kind 'noncomp)
                   (if (and fast-pframe
                            (null? prefix) (null? marks) (null? barriers) (null? handlers)
                            (not denv-delta))
                       (%commit-noncomp-thunk-fast! fast-cst fast-pframe fast-rest sub-k proc a1)
                       (%invoke-noncomp-thunk sub-k prefix marks barriers handlers tag denv-delta
                                              (if (eq? a1 %ABSENT) proc (lambda () (proc a1))))))
                  (else
                   (%invoke-raw-thunk sub-k prefix marks barriers handlers
                                      (if (eq? a1 %ABSENT) proc (lambda () (proc a1))))))))
             ((fx= prev %CONT-MULTISHOT-COW)
              (let ((thunk (if (eq? a1 %ABSENT) proc (lambda () (proc a1)))))
                (cond
                  ((eq? kind 'composable)
                   (%invoke-composable-thunk (%osc-sub-k-fast cell)
                                             (%osc-prefix-fast cell)
                                             (%osc-marks-fast cell)
                                             (%osc-handlers-fast cell)
                                             (%osc-denv-delta-fast cell)
                                             thunk))
                  ((eq? kind 'noncomp)
                   (%invoke-noncomp-thunk (%osc-sub-k-fast cell)
                                          (%osc-prefix-fast cell)
                                          (%osc-marks-fast cell)
                                          (%osc-barriers-fast cell)
                                          (%osc-handlers-fast cell)
                                          (%osc-tag-fast cell)
                                          (%osc-denv-delta-fast cell)
                                          thunk))
                  (else
                   (%invoke-raw-thunk (%osc-sub-k-fast cell)
                                      (%osc-prefix-fast cell)
                                      (%osc-marks-fast cell)
                                      (%osc-barriers-fast cell)
                                      (%osc-handlers-fast cell)
                                      thunk)))))
             (else
              (raise (make-consumed-continuation-error "one-shot continuation already consumed" k))))))))))

(define (%call-in-continuation-fast k proc a1)
  (let ((cell (%extract-any-cont-cell-fast k)))
    (if cell
        (if (eq? (##closure-code k) %one-shot-closure-code)
            (%call-in-one-shot-cell-fast cell k proc a1)
            (let ((kind (%osc-kind-fast cell)))
              (cond
                ((eq? kind 'composable)
                 (let ((prefix (%osc-prefix-fast cell))
                       (marks (%osc-marks-fast cell))
                       (handlers (%osc-handlers-fast cell))
                       (denv-delta (%osc-denv-delta-fast cell)))
                   (if (and (null? prefix) (null? marks) (null? handlers) (not denv-delta))
                       (##continuation-capture %composable-thunk-fast! (%osc-sub-k-fast cell) proc a1)
                       (%invoke-composable-thunk (%osc-sub-k-fast cell) prefix marks handlers denv-delta
                                                 (if (eq? a1 %ABSENT) proc (lambda () (proc a1)))))))
                ((eq? kind 'noncomp)
                 (%invoke-noncomp-thunk (%osc-sub-k-fast cell)
                                        (%osc-prefix-fast cell)
                                        (%osc-marks-fast cell)
                                        (%osc-barriers-fast cell)
                                        (%osc-handlers-fast cell)
                                        (%osc-tag-fast cell)
                                        (%osc-denv-delta-fast cell)
                                        (if (eq? a1 %ABSENT) proc (lambda () (proc a1)))))
                (else
                 (%invoke-raw-thunk (%osc-sub-k-fast cell)
                                    (%osc-prefix-fast cell)
                                    (%osc-marks-fast cell)
                                    (%osc-barriers-fast cell)
                                    (%osc-handlers-fast cell)
                                    (if (eq? a1 %ABSENT) proc (lambda () (proc a1))))))))
        (if (##continuation? k)
            (if (eq? a1 %ABSENT)
                (##continuation-graft k proc)
                (##continuation-graft k proc a1))
            (error "call-in-continuation: expected continuation" k)))))

(define (call-in-continuation k proc
                              #!optional
                              (a1 %ABSENT) (a2 %ABSENT) (a3 %ABSENT)
                              #!rest more)
  (if (not (procedure? proc))
      (error "call-in-continuation: expected procedure" proc))
  (if (eq? a2 %ABSENT)
      (%call-in-continuation-fast k proc a1)
      (%call-in-continuation-thunk
       k
       (cond
         ((eq? a3 %ABSENT) (lambda () (proc a1 a2)))
         ((null? more)     (lambda () (proc a1 a2 a3)))
         (else             (lambda () (apply proc a1 a2 a3 more)))))))

(define (call-in k proc
                 #!optional
                 (a1 %ABSENT) (a2 %ABSENT) (a3 %ABSENT)
                 #!rest more)
  (if (not (procedure? proc))
      (error "call-in: expected procedure" proc))
  (let ((cell (%extract-any-cont-cell-fast k)))
    (if cell
        (begin
          (if (eq? (%osc-kind-fast cell) 'composable)
              (error "call-in: expected non-composable continuation" k))
          (if (eq? a2 %ABSENT)
              (if (eq? (##closure-code k) %one-shot-closure-code)
                  (%call-in-one-shot-cell-fast cell k proc a1)
                  (%call-in-continuation-fast k proc a1))
              (%call-in-continuation-thunk
               k
               (cond
                 ((eq? a3 %ABSENT) (lambda () (proc a1 a2)))
                 ((null? more)     (lambda () (proc a1 a2 a3)))
                 (else             (lambda () (apply proc a1 a2 a3 more)))))))
        (if (##continuation? k)
            (cond
              ((eq? a1 %ABSENT) (##continuation-graft k proc))
              ((eq? a2 %ABSENT) (##continuation-graft k proc a1))
              ((eq? a3 %ABSENT) (##continuation-graft k proc a1 a2))
              ((null? more)     (##continuation-graft k proc a1 a2 a3))
              (else             (##continuation-graft k (lambda () (apply proc a1 a2 a3 more)))))
            (error "call-in: expected non-composable continuation" k)))))

(define (return-to k
                   #!optional
                   (a1 %ABSENT) (a2 %ABSENT) (a3 %ABSENT)
                   #!rest more)
  (let ((cell (%extract-any-cont-cell-fast k)))
    (if cell
        (let ((kind (%osc-kind-fast cell)))
          (if (eq? kind 'composable)
              (error "return-to: expected non-composable continuation" k))
          (if (eq? (##closure-code k) %one-shot-closure-code)
              (%invoke-one-shot-cell cell k a1 a2 a3 more)
              (if (eq? kind 'noncomp)
                  (%invoke-noncomp-cell cell a1 a2 a3 more)
                  (%invoke-raw-cell cell a1 a2 a3 more))))
        (if (##continuation? k)
            (cond
              ((eq? a1 %ABSENT) (##continuation-return k))
              ((eq? a2 %ABSENT) (##continuation-return k a1))
              ((eq? a3 %ABSENT) (##continuation-return k a1 a2))
              ((null? more)     (##continuation-return k a1 a2 a3))
              (else             (##apply ##continuation-return k a1 a2 a3 more)))
            (error "return-to: expected non-composable continuation" k)))))

(define (call-in-one-shot-continuation k proc
                                       #!optional
                                       (a1 %ABSENT) (a2 %ABSENT) (a3 %ABSENT)
                                       #!rest more)
  (if (not (procedure? proc))
      (error "call-in-one-shot-continuation: expected procedure" proc))
  (let ((cell (%extract-one-shot-cell-fast k)))
    (if (not cell)
        (error "call-in-one-shot-continuation: expected one-shot continuation" k))
    (if (eq? a2 %ABSENT)
        (%call-in-one-shot-cell-fast cell k proc a1)
        (%call-in-one-shot-cell
         cell
         k
         (cond
           ((eq? a3 %ABSENT) (lambda () (proc a1 a2)))
           ((null? more)     (lambda () (proc a1 a2 a3)))
           (else             (lambda () (apply proc a1 a2 a3 more))))))))

(define (call-in-one-shot k proc
                          #!optional
                          (a1 %ABSENT) (a2 %ABSENT) (a3 %ABSENT)
                          #!rest more)
  (if (not (procedure? proc))
      (error "call-in-one-shot: expected procedure" proc))
  (let ((cell (%extract-one-shot-cell-fast k)))
    (if (not (and cell (not (eq? (%osc-kind-fast cell) 'composable))))
        (error "call-in-one-shot: expected non-composable one-shot continuation" k))
    (if (eq? a2 %ABSENT)
        (%call-in-one-shot-cell-fast cell k proc a1)
        (%call-in-one-shot-cell
         cell
         k
         (cond
           ((eq? a3 %ABSENT) (lambda () (proc a1 a2)))
           ((null? more)     (lambda () (proc a1 a2 a3)))
           (else             (lambda () (apply proc a1 a2 a3 more))))))))

(define (return-to-one-shot k
                            #!optional
                            (a1 %ABSENT) (a2 %ABSENT) (a3 %ABSENT)
                            #!rest more)
  (let ((cell (%extract-one-shot-cell-fast k)))
    (if (not (and cell (not (eq? (%osc-kind-fast cell) 'composable))))
        (error "return-to-one-shot: expected non-composable one-shot continuation" k))
    (%invoke-one-shot-cell cell k a1 a2 a3 more)))

;;;============================================================================

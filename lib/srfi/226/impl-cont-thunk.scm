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
                  (%raise-continuation-violation #f))
              (let ((mc (%st-mc cst))
                    (tag (%osc-tag-fast cell)))
                (if (not (or (and (pair? mc)
                                  (eq? (%pf-kind (car mc)) 'prompt)
                                  (eq? (%pf-tag (car mc)) tag))
                             (%mc-find-tail-slow mc tag)))
                    (%raise-continuation-violation tag)))))
           ((eq? kind 'raw)
            (let ((cst (%tc-current)))
              (if (%entering-barrier? (%osc-barriers-fast cell) (%st-barriers cst))
                  (%raise-continuation-violation #f))))))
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


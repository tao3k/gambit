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
                  (%raise-continuation-violation #f))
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
                        (%raise-continuation-violation tag))))))
           ((eq? kind 'raw)
            (let ((cst (%tc-fast))
                  (barriers (%osc-barriers-fast cell)))
              (if (and (pair? barriers) (%entering-barrier? barriers (%st-barriers cst)))
                  (%raise-continuation-violation #f)))))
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

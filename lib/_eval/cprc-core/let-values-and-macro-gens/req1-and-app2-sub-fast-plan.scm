
(define (##eval-analyze-req1-fast-plan body)
  ;; Recognize:
  ;;  1) Pure countdown: (if (> n k-lo) (self (- n k-step)) alt) or (>=), if2/if3
  ;;  2) Side-effecting 2-arg call countdown:
  ;;     (if (> n k-lo) (begin (glo-fn a1 a2) (self (- n k-step)))) (if2)
  (let ((is-if3 (##eval-code-match? body ##cprc-if3))
        (is-if2 (##eval-code-match? body ##cprc-if2)))
    (if (or is-if3 is-if2)
        (let* ((pred (macro-code-ref body 0))
               (con  (macro-code-ref body 1))
               (alt  (if is-if3 (macro-code-ref body 2) #f))
               (is-seq (and is-if2 (##eval-code-match? con ##cprc-seq)))
               (eff (if is-seq (macro-code-ref con 0) #f))
               (tail (if is-seq (macro-code-ref con 1) con)))
          (if (and (##eval-code-match? pred ##cprc-app2-sub)
                   (##eval-code-match? tail ##cprc-app1-red))
              (let ((p-op (macro-code-ref pred 0))
                    (p-a1 (macro-code-ref pred 1))
                    (p-a2 (macro-code-ref pred 2))
                    (c-op (macro-code-ref tail 0))
                    (c-arg (macro-code-ref tail 1)))
                (if (and (##eval-code-match? p-op ##cprc-glo-ref)
                         (let ((g (macro-code-ref p-op 0)))
                           (or (##eq? g ##eval-gv-gt)
                               (##eq? g ##eval-gv-ge)))
                         (##eval-code-match? p-a1 ##cprc-loc-ref-0-2)
                         (##eval-code-match? p-a2 ##cprc-cst)
                         (##fixnum? (macro-code-ref p-a2 0))
                         (or (##eval-code-match? c-op ##cprc-glo-ref)
                             (##eval-code-match? c-op ##cprc-loc-ref-1-1))
                         (##eval-code-match? c-arg ##cprc-app2-sub))
                    (let ((s-op (macro-code-ref c-arg 0))
                          (s-a1 (macro-code-ref c-arg 1))
                          (s-a2 (macro-code-ref c-arg 2)))
                      (if (and (##eval-code-match? s-op ##cprc-glo-ref)
                               (##eq? (macro-code-ref s-op 0) ##eval-gv-sub)
                               (##eval-code-match? s-a1 ##cprc-loc-ref-0-2)
                               (##eval-code-match? s-a2 ##cprc-cst)
                               (let ((ks (macro-code-ref s-a2 0)))
                                 (and (##fixnum? ks)
                                      (##fx> ks 0)
                                      (##fx<= ks 1000000)))
                               (let ((klo (macro-code-ref p-a2 0))
                                     (ks  (macro-code-ref s-a2 0)))
                                 (##fx>= klo (##fx+ (##least-fixnum) ks))))
                          (let* ((cmp-gv (macro-code-ref p-op 0))
                                 (cmp-prim (##eval-prim-binding cmp-gv))
                                 (step-gv (macro-code-ref s-op 0))
                                 (step-prim (##eval-prim-binding step-gv))
                                 (cmp-kind (if (##eq? cmp-gv ##eval-gv-gt) 0 1))
                                 (self-glo? (##eval-code-match? c-op ##cprc-glo-ref))
                                 (self-var (if self-glo? (macro-code-ref c-op 0) #f)))
                            (if (and cmp-prim step-prim)
                                (if is-seq
                                    ;; Side-effecting loop: require eff = (glo-op a1 a2)
                                    (if (##eval-code-match? eff ##cprc-app2-sub)
                                        (let* ((e-op (macro-code-ref eff 0))
                                               (e-a1 (macro-code-ref eff 1))
                                               (e-a2 (macro-code-ref eff 2))
                                               (d1 (##eval-analyze-var-ref e-a1))
                                               (d2 (##eval-analyze-var-ref e-a2)))
                                          (if (and (##eval-code-match? e-op ##cprc-glo-ref)
                                                   d1 d2)
                                              (let ((steppers
                                                     (##eval-dedup-steppers
                                                      (##vector
                                                       (macro-code-stepper pred) 1
                                                       (macro-code-stepper p-op) 6
                                                       (macro-code-stepper p-a1) 6
                                                       (macro-code-stepper p-a2) 7
                                                       (macro-code-stepper eff) 1
                                                       (macro-code-stepper e-op) 6
                                                       (macro-code-stepper e-a1) (##eval-var-ref-step-idx e-a1)
                                                       (macro-code-stepper e-a2) (##eval-var-ref-step-idx e-a2)
                                                       (macro-code-stepper tail) 1
                                                       (macro-code-stepper c-op) 6
                                                       (macro-code-stepper c-arg) 1
                                                       (macro-code-stepper s-op) 6
                                                       (macro-code-stepper s-a1) 6
                                                       (macro-code-stepper s-a2) 7))))
                                                ;; 17-element vector => side-effecting countdown plan
                                                (##vector
                                                 cmp-kind
                                                 cmp-gv
                                                 (macro-code-ref p-a2 0)
                                                 step-gv
                                                 (macro-code-ref s-a2 0)
                                                 self-glo?
                                                 self-var
                                                 #f
                                                 #t
                                                 (##void)
                                                 #f
                                                 steppers
                                                 cmp-prim
                                                 step-prim
                                                 (macro-code-ref e-op 0)
                                                 d1
                                                 d2))
                                              #f))
                                        #f)
                                    (let* ((alt-cst? (if is-if2
                                                         #t
                                                         (##eval-code-match? alt ##cprc-cst)))
                                           (alt-val (if is-if2
                                                        (##void)
                                                        (if alt-cst? (macro-code-ref alt 0) #f)))
                                           (alt-st (if (and is-if3 alt-cst?)
                                                       (macro-code-stepper alt)
                                                       #f))
                                           (steppers
                                            (##eval-dedup-steppers
                                             (##vector
                                              (macro-code-stepper pred) 1
                                              (macro-code-stepper p-op) 6
                                              (macro-code-stepper p-a1) 6
                                              (macro-code-stepper p-a2) 7
                                              (macro-code-stepper tail) 1
                                              (macro-code-stepper c-op) 6
                                              (macro-code-stepper c-arg) 1
                                              (macro-code-stepper s-op) 6
                                              (macro-code-stepper s-a1) 6
                                              (macro-code-stepper s-a2) 7))))
                                      ;; 14-element vector => pure countdown plan
                                      (##vector
                                       cmp-kind
                                       cmp-gv
                                       (macro-code-ref p-a2 0)
                                       step-gv
                                       (macro-code-ref s-a2 0)
                                       self-glo?
                                       self-var
                                       alt
                                       alt-cst?
                                       alt-val
                                       alt-st
                                       steppers
                                       cmp-prim
                                       step-prim)))
                                #f))
                          #f))
                    #f))
              #f))
        #f)))

(define (##eval-analyze-app2-sub-fast-plan stepper oper arg1 arg2)
  ;; Recognize binary fixnum op on (loc-ref, cst-fixnum)
  (if (and (##eval-code-match? oper ##cprc-glo-ref)
           (##eval-code-match? arg2 ##cprc-cst)
           (##fixnum? (macro-code-ref arg2 0)))
      (let ((gv (macro-code-ref oper 0))
            (loc-kind (##eval-loc-ref-kind arg1)))
        (if loc-kind
            (let ((op-kind
                   (cond ((##eq? gv ##eval-gv-gt)  0)
                         ((##eq? gv ##eval-gv-sub) 1)
                         ((##eq? gv ##eval-gv-add) 2)
                         ((##eq? gv ##eval-gv-lt)  3)
                         ((##eq? gv ##eval-gv-eq)  4)
                         ((##eq? gv ##eval-gv-ge)  5)
                         ((##eq? gv ##eval-gv-le)  6)
                         (else #f)))
                  (prim (##eval-prim-binding gv)))
              (if (and op-kind prim)
                  (##vector
                   op-kind
                   gv
                   loc-kind
                   (macro-code-ref arg2 0)
                   (##eval-dedup-steppers
                    (##vector
                     stepper 1
                     (macro-code-stepper oper) 6
                     (macro-code-stepper arg1) 6
                     (macro-code-stepper arg2) 7))
                   prim)
                  #f))
            #f))
      #f))


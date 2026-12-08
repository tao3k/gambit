
(define ##cprc-app-red
  (macro-make-cprc
   (let ((oper (macro-code-run (^ 0))))
     (let loop ((i 1) (rev-args '()))
       (if (##fx< i (macro-code-length $code))
           (let ((new-rev-args
                  (##cons (macro-code-run (macro-code-ref $code i)) rev-args)))
             (##check-heap-limit)
             (loop (##fx+ i 1) new-rev-args))
           (let ((args (##reverse rev-args)))
             (macro-force-vars (oper)
               (if (##not (##procedure? oper))
                   (##first-argument ;; keep $code and rte in environment-map
                    (##raise-nonprocedure-operator-exception oper args $code rte)
                    $code
                    rte)
                   (macro-call-step! (oper args)
                     (begin
                       (##first-argument $code rte);;;;;;;;;obsolete?
                       (##apply oper args)))))))))))

(define ##cprc-app0-sub
  (macro-make-cprc
   (let ((oper (macro-code-run (^ 0))))
     (macro-force-vars (oper)
       (if (##not (##procedure? oper))
           (##first-argument ;; keep $code and rte in environment-map
            (##raise-nonprocedure-operator-exception oper '() $code rte)
            $code
            rte)
           (##subproblem-apply0 $code rte oper))))))

(define ##cprc-app1-sub
  (macro-make-cprc
   (let* ((oper (macro-code-run (^ 0)))
          (arg1 (macro-code-run (^ 1))))
     (macro-force-vars (oper)
       (if (##not (##procedure? oper))
           (let ((args (##list arg1)))
             (##check-heap-limit)
             (##first-argument ;; keep $code and rte in environment-map
              (##raise-nonprocedure-operator-exception oper args $code rte)
              $code
              rte))
           (##subproblem-apply1 $code rte oper arg1))))))

(define ##cprc-app2-sub
  (macro-make-cprc
   (let ((plan (^ 3)))
     (if (and plan
              (macro-eval-steppers-inactive? (##vector-ref plan 4))
              (macro-eval-prim-eq? (##vector-ref plan 1) (##vector-ref plan 5)))
         (let* ((lk (##vector-ref plan 2))
                (a (cond ((##fx= lk 2) (macro-rte-ref rte 2))
                         ((##fx= lk 1) (macro-rte-ref rte 1))
                         ((##fx= lk 3) (macro-rte-ref rte 3))
                         ((##fx= lk 11) (macro-rte-ref (macro-rte-up rte) 1))
                         ((##fx= lk 12) (macro-rte-ref (macro-rte-up rte) 2))
                         (else (macro-rte-ref (macro-rte-up rte) 3)))))
           (if (##fixnum? a)
               (let ((k (##vector-ref plan 3))
                     (op-kind (##vector-ref plan 0)))
                 (cond ((##fx= op-kind 0) (##fx> a k))
                       ((##fx= op-kind 1)
                        (or (##fx-? a k)
                            (##subproblem-apply2 $code rte (glo-access-ref (##vector-ref plan 1)) a k)))
                       ((##fx= op-kind 2)
                        (or (##fx+? a k)
                            (##subproblem-apply2 $code rte (glo-access-ref (##vector-ref plan 1)) a k)))
                       ((##fx= op-kind 3) (##fx< a k))
                       ((##fx= op-kind 4) (##fx= a k))
                       ((##fx= op-kind 5) (##fx>= a k))
                       (else (##fx<= a k))))
               (let* ((oper (macro-code-run (^ 0)))
                      (arg1 (macro-code-run (^ 1)))
                      (arg2 (macro-code-run (^ 2))))
                 (macro-force-vars (oper)
                   (if (##not (##procedure? oper))
                       (let ((args (##list arg1 arg2)))
                         (##check-heap-limit)
                         (##first-argument
                          (##raise-nonprocedure-operator-exception oper args $code rte)
                          $code
                          rte))
                       (##subproblem-apply2 $code rte oper arg1 arg2))))))
         (let* ((oper (macro-code-run (^ 0)))
                (arg1 (macro-code-run (^ 1)))
                (arg2 (macro-code-run (^ 2))))
           (macro-force-vars (oper)
             (if (##not (##procedure? oper))
                 (let ((args (##list arg1 arg2)))
                   (##check-heap-limit)
                   (##first-argument ;; keep $code and rte in environment-map
                    (##raise-nonprocedure-operator-exception oper args $code rte)
                    $code
                    rte))
                 (##subproblem-apply2 $code rte oper arg1 arg2))))))))

(define ##cprc-app3-sub
  (macro-make-cprc
   (let* ((oper (macro-code-run (^ 0)))
          (arg1 (macro-code-run (^ 1)))
          (arg2 (macro-code-run (^ 2)))
          (arg3 (macro-code-run (^ 3))))
     (macro-force-vars (oper)
       (if (##not (##procedure? oper))
           (let ((args (##list arg1 arg2 arg3)))
             (##check-heap-limit)
             (##first-argument ;; keep $code and rte in environment-map
              (##raise-nonprocedure-operator-exception oper args $code rte)
              $code
              rte))
           (##subproblem-apply3 $code rte oper arg1 arg2 arg3))))))

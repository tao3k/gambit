(define ##cprc-prc-req0
  (macro-make-cprc
   (macro-lambda-step! ()
     (letrec ((proc
               (lambda arg1-and-up

                 (##define-macro (execute)
                   `(if (##not (##null? arg1-and-up))
                        (##raise-wrong-number-of-arguments-exception
                         proc
                         arg1-and-up)
                        (let ((plan (^ 1)))
                          (if (and plan
                                   (macro-eval-steppers-inactive? (##vector-ref plan 4))
                                   (macro-eval-prim-eq? (##vector-ref plan 0) (##vector-ref plan 5))
                                   (macro-eval-prim-eq? (##vector-ref plan 1) (##vector-ref plan 6))
                                   (macro-eval-prim-eq? (##vector-ref plan 2) (##vector-ref plan 7)))
                              (let ((v (macro-thread-specific (macro-current-thread)))
                                    (k (##vector-ref plan 3)))
                                (if (and (##vector? v)
                                         (##fx< k (##vector-length v))
                                         (let ((elem (##vector-ref v k)))
                                           (and (##fixnum? elem)
                                                (##fx< elem (##greatest-fixnum)))))
                                    (##vector-inc! v k 1)
                                    (let* (($code (^ 0))
                                           (rte (macro-make-rte rte proc)))
                                      (##first-argument #f)
                                      (##check-heap-limit)
                                      (macro-code-run $code))))
                              (let* (($code (^ 0))
                                     (rte (macro-make-rte rte proc)))
                                (##first-argument #f) ;; make sure $code and rte are in environment-map
                                (##check-heap-limit)
                                (macro-code-run $code))))))

                 (let ((entry-hook (^ 2)))
                   (if entry-hook
                       (let ((exec (lambda () (execute))))
                         (##check-heap-limit)
                         (entry-hook proc arg1-and-up exec))
                       (execute))))))

       (##check-heap-limit)
       (##first-argument ;; keep $code and rte in environment-map
        proc
        $code
        rte)))))

(define ##cprc-prc-req1
  (macro-make-cprc
   (macro-lambda-step! ()
     (letrec ((proc
               (lambda (#!optional (arg1 (macro-absent-obj))
                        #!rest arg2-and-up)

                 (##define-macro (execute)
                   `(if (or (##eq? arg1 (macro-absent-obj))
                            (##not (##null? arg2-and-up)))
                        (let ((args
                               (cond ((##eq? arg1 (macro-absent-obj))
                                      '())
                                     (else
                                      (##cons arg1 arg2-and-up)))))
                          (##check-heap-limit)
                          (##first-argument $code rte)
                          (##raise-wrong-number-of-arguments-exception
                           proc
                           args))
                        (let ((plan (^ 1)))
                          (if (and plan
                                   (##fixnum? arg1)
                                   (macro-eval-steppers-inactive? (##vector-ref plan 11))
                                   (macro-eval-prim-eq? (##vector-ref plan 1) (##vector-ref plan 12))
                                   (macro-eval-prim-eq? (##vector-ref plan 3) (##vector-ref plan 13))
                                   (##eq? (if (##vector-ref plan 5)
                                              (glo-access-ref (##vector-ref plan 6))
                                              (macro-rte-ref rte 1))
                                          proc))
                              (if (##fx= (##vector-length plan) 17)
                                  ;; Guarded side-effecting countdown loop:
                                  ;; revalidates steppers/globals/self and reads live bindings each iteration.
                                  (let ((cmp-kind  (##vector-ref plan 0))
                                        (cmp-gv    (##vector-ref plan 1))
                                        (k-lo      (##vector-ref plan 2))
                                        (step-gv   (##vector-ref plan 3))
                                        (k-step    (##vector-ref plan 4))
                                        (self-glo? (##vector-ref plan 5))
                                        (self-var  (##vector-ref plan 6))
                                        (steppers  (##vector-ref plan 11))
                                        (cmp-prim  (##vector-ref plan 12))
                                        (step-prim (##vector-ref plan 13))
                                        (eff-gv    (##vector-ref plan 14))
                                        (d1        (##vector-ref plan 15))
                                        (d2        (##vector-ref plan 16)))
                                    (let loop ((n arg1))
                                      (if (and (##fixnum? n)
                                               (macro-eval-steppers-inactive? steppers)
                                               (macro-eval-prim-eq? cmp-gv cmp-prim)
                                               (macro-eval-prim-eq? step-gv step-prim)
                                               (##eq? (if self-glo?
                                                          (glo-access-ref self-var)
                                                          (macro-rte-ref rte 1))
                                                      proc))
                                          (if (if (##fx= cmp-kind 0)
                                                  (##fx> n k-lo)
                                                  (##fx>= n k-lo))
                                              (let ((fn (glo-access-ref eff-gv)))
                                                (if (##procedure? fn)
                                                    (let ((v1 (macro-eval-read-var-ref rte proc n d1))
                                                          (v2 (macro-eval-read-var-ref rte proc n d2)))
                                                      (if (or (macro-unbound? v1)
                                                              (macro-unbound? v2))
                                                          (let* (($code (^ 0))
                                                                 (rte (macro-make-rte rte proc n)))
                                                            (##first-argument #f)
                                                            (##check-heap-limit)
                                                            (macro-code-run $code))
                                                          (begin
                                                            (fn v1 v2)
                                                            (loop (##fx- n k-step)))))
                                                    (let* (($code (^ 0))
                                                           (rte (macro-make-rte rte proc n)))
                                                      (##first-argument #f)
                                                      (##check-heap-limit)
                                                      (macro-code-run $code))))
                                              (##void))
                                          (let* (($code (^ 0))
                                                 (rte (macro-make-rte rte proc n)))
                                            (##first-argument #f)
                                            (##check-heap-limit)
                                            (macro-code-run $code)))))
                                  (let* ((cmp-kind (##vector-ref plan 0))
                                         (k-lo     (##vector-ref plan 2))
                                         (k-step   (##vector-ref plan 4))
                                         (n2 (if (##fx= cmp-kind 0)
                                                 (##eval-countdown-run-gt-sub arg1 k-lo k-step)
                                                 (##eval-countdown-run-ge-sub arg1 k-lo k-step))))
                                    (if (if (##fx= cmp-kind 0)
                                            (##fx<= n2 k-lo)
                                            (##fx< n2 k-lo))
                                        (let ((alt-cst? (##vector-ref plan 8))
                                              (alt-st   (##vector-ref plan 10)))
                                          (if (and alt-cst?
                                                   (or (##not alt-st)
                                                       (##not (##vector-ref alt-st 7))))
                                              (##vector-ref plan 9)
                                              (let* (($code (##vector-ref plan 7))
                                                     (rte (macro-make-rte rte proc n2)))
                                                (##first-argument #f)
                                                (##check-heap-limit)
                                                (macro-code-run $code))))
                                        ;; Poll-boundary deopt: materialize genuine fresh RTE at exact n2
                                        ;; and enter original body where the real ___POLL delivers interrupts.
                                        (let* (($code (^ 0))
                                               (rte (macro-make-rte rte proc n2)))
                                          (##first-argument #f)
                                          (##check-heap-limit)
                                          (macro-code-run $code)))))
                              (let* (($code (^ 0))
                                     (rte
                                      (begin
                                        (cond-expand
                                          (dev-restore-rte
                                           (if (##c-code
                                                "extern int ___dev_restore_at_rte(___processor_state, ___WORD);
                                                 ___RESULT = ___BOOLEAN(___dev_restore_at_rte(___ps, ___ARG1));"
                                                arg1)
                                               (if (##gc-without-exceptions)
                                                   (##error "RTE restoration diagnostic overflow"))))
                                          (else (##void)))
                                        (macro-make-rte rte proc arg1))))
                                (##first-argument #f) ;; make sure $code and rte are in environment-map
                                (##check-heap-limit)
                                (macro-code-run $code))))))

                 (let ((entry-hook (^ 2)))
                   (if entry-hook
                       (let* ((args
                               (##cons arg1 arg2-and-up))
                              (exec
                               (lambda () (execute))))
                         (##check-heap-limit)
                         (##first-argument $code rte)
                         (entry-hook proc args exec))
                       (execute))))))

       (##check-heap-limit)
       (##first-argument ;; keep $code and rte in environment-map
        proc
        $code
        rte)))))

(define ##cprc-prc-req2
  (macro-make-cprc
   (macro-lambda-step! ()
     (letrec ((proc
               (lambda (#!optional (arg1 (macro-absent-obj))
                                   (arg2 (macro-absent-obj))
                        #!rest arg3-and-up)

                 (##define-macro (execute)
                   `(if (or (##eq? arg2 (macro-absent-obj))
                            (##not (##null? arg3-and-up)))
                        (let ((args
                               (cond ((##eq? arg1 (macro-absent-obj))
                                      '())
                                     ((##eq? arg2 (macro-absent-obj))
                                      (##list arg1))
                                     (else
                                      (##cons arg1
                                              (##cons arg2 arg3-and-up))))))
                          (##check-heap-limit)
                          (##first-argument $code rte)
                          (##raise-wrong-number-of-arguments-exception
                           proc
                           args))
                        (let* (($code (^ 0))
                               (rte (macro-make-rte rte proc arg1 arg2)))
                          (##first-argument #f) ;; make sure $code and rte are in environment-map
                          (##check-heap-limit)
                          (macro-code-run $code))))

                 (let ((entry-hook (^ 1)))
                   (if entry-hook
                       (let* ((args
                               (##cons arg1
                                       (##cons arg2 arg3-and-up)))
                              (exec
                               (lambda () (execute))))
                         (##check-heap-limit)
                         (##first-argument $code rte)
                         (entry-hook proc args exec))
                       (execute))))))

       (##check-heap-limit)
       (##first-argument ;; keep $code and rte in environment-map
        proc
        $code
        rte)))))

(define ##cprc-prc-req3
  (macro-make-cprc
   (macro-lambda-step! ()
     (letrec ((proc
               (lambda (#!optional (arg1 (macro-absent-obj))
                                   (arg2 (macro-absent-obj))
                                   (arg3 (macro-absent-obj))
                        #!rest arg4-and-up)

                 (##define-macro (execute)
                   `(if (or (##eq? arg3 (macro-absent-obj))
                            (##not (##null? arg4-and-up)))
                        (let ((args
                               (cond ((##eq? arg1 (macro-absent-obj))
                                      '())
                                     ((##eq? arg2 (macro-absent-obj))
                                      (##list arg1))
                                     ((##eq? arg3 (macro-absent-obj))
                                      (##list arg1 arg2))
                                     (else
                                      (##cons arg1
                                              (##cons arg2
                                                      (##cons arg3
                                                              arg4-and-up)))))))
                          (##check-heap-limit)
                          (##first-argument $code rte)
                          (##raise-wrong-number-of-arguments-exception
                           proc
                           args))
                        (let* (($code (^ 0))
                               (rte (macro-make-rte rte proc arg1 arg2 arg3)))
                          (##first-argument #f) ;; make sure $code and rte are in environment-map
                          (##check-heap-limit)
                          (macro-code-run $code))))

                 (let ((entry-hook (^ 1)))
                   (if entry-hook
                       (let* ((args
                               (##cons arg1
                                       (##cons arg2
                                               (##cons arg3 arg4-and-up))))
                              (exec
                               (lambda () (execute))))
                         (##check-heap-limit)
                         (##first-argument $code rte)
                         (entry-hook proc args exec))
                       (execute))))))

       (##check-heap-limit)
       (##first-argument ;; keep $code and rte in environment-map
        proc
        $code
        rte)))))

(define ##cprc-prc-req
  (macro-make-cprc
   (macro-lambda-step! ()
     (letrec ((proc
               (lambda args

                 (define (execute)
                   (let ((ns (^ 1)))
                     (let ((inner-rte (macro-make-rte* rte ns)))
                       (##check-heap-limit)
                       (macro-rte-set! inner-rte 1 proc)
                       (let loop ((i 2) (lst args))
                         (if (##fx< ns i)
                             (if (##pair? lst)
                                 (##raise-wrong-number-of-arguments-exception
                                  proc
                                  args)
                                 (let* (($code (^ 0))
                                        (rte (##first-argument inner-rte rte)))
                                   (macro-code-run $code)))
                             (if (##pair? lst)
                                 (begin
                                   (macro-rte-set! inner-rte i (##car lst))
                                   (loop (##fx+ i 1) (##cdr lst)))
                                 (##raise-wrong-number-of-arguments-exception
                                  proc
                                  args)))))))

                 (let ((entry-hook (^ 2)))
                   (if entry-hook
                       (let ((exec
                              (lambda () (execute))))
                         (##check-heap-limit)
                         (##first-argument $code rte)
                         (entry-hook proc args exec))
                       (execute))))))

       (##check-heap-limit)
       (##first-argument ;; keep $code and rte in environment-map
        proc
        $code
        rte)))))

(define ##gen-prc-req-aux
  (macro-make-gen (stepper frame body)
    (let ((n (##length frame)))
      (case n
        ((0)
         (macro-make-code ##cprc-prc-req0 cte src stepper (body)
           (##eval-analyze-req0-fast-plan body)
           #f
           frame))
        ((1)
         (macro-make-code ##cprc-prc-req1 cte src stepper (body)
           (##eval-analyze-req1-fast-plan body)
           #f
           frame))
        ((2)
         (macro-make-code ##cprc-prc-req2 cte src stepper (body)
           #f
           frame))
        ((3)
         (macro-make-code ##cprc-prc-req3 cte src stepper (body)
           #f
           frame))
        (else
         (let ((n+1 (##fx+ n 1)))
           (macro-make-code ##cprc-prc-req  cte src stepper (body)
             n+1
             #f
             frame)))))))

(define ##gen-prc-req
  (macro-make-gen (frame body)
    (let ((stepper (##current-stepper)))
      (macro-gen ##gen-prc-req-aux src stepper frame body))))

(define ##gen-prc-req-no-step
  (macro-make-gen (frame body)
    (let ((stepper (##no-stepper)))
      (macro-gen ##gen-prc-req-aux src stepper frame body))))

(define ##cprc-prc-rest
  (macro-make-cprc
   (macro-lambda-step! ()
     (letrec ((proc
               (lambda args

                 (define (execute)
                   (let ((ns (^ 1)))
                     (let ((inner-rte (macro-make-rte* rte ns)))
                       (##check-heap-limit)
                       (macro-rte-set! inner-rte 1 proc)
                       (let loop ((i 2) (lst args))
                         (if (##fx< i ns)
                             (if (##pair? lst)
                                 (begin
                                   (macro-rte-set! inner-rte i (##car lst))
                                   (loop (##fx+ i 1) (##cdr lst)))
                                 (##raise-wrong-number-of-arguments-exception
                                  proc
                                  args))
                             (begin
                               (macro-rte-set! inner-rte i lst)
                               (let* (($code (^ 0))
                                      (rte (##first-argument inner-rte rte)))
                                 (macro-code-run $code))))))))

                 (let ((entry-hook (^ 2)))
                   (if entry-hook
                       (let ((exec
                              (lambda () (execute))))
                         (##check-heap-limit)
                         (##first-argument $code rte)
                         (entry-hook proc args exec))
                       (execute))))))

       (##check-heap-limit)
       (##first-argument ;; keep $code and rte in environment-map
        proc
        $code
        rte)))))

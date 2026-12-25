(define ##gen-cond-if
  (macro-make-gen (val1 val2 val3)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-cond-if cte src stepper (val1 val2 val3)))))

(define ##cprc-cond-or
  (macro-make-cprc
   (let ((pred (macro-code-run (^ 0))))
     (macro-force-vars (pred)
       (if (macro-true? pred)
           pred
           (macro-code-run (^ 1)))))))

(define ##gen-cond-or
  (macro-make-gen (val1 val2)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-cond-or cte src stepper (val1 val2)))))

(define ##cprc-cond-send-red
  (macro-make-cprc
   (let ((pred (macro-code-run (^ 0))))
     (macro-force-vars (pred)
       (if (macro-true? pred)
           (let ((oper (macro-code-run (^ 1))))
             (macro-force-vars (oper)
               (if (##not (##procedure? oper))
                   (let ((args (##list pred)))
                     (##check-heap-limit)
                     (##first-argument ;; keep $code and rte in environment-map
                      (##raise-nonprocedure-operator-exception oper args $code rte)
                      $code
                      rte))
                   (macro-call-step! (oper pred)
                     (oper pred)))))
           (macro-code-run (^ 2)))))))

(define ##cprc-cond-send-sub
  (macro-make-cprc
   (let ((pred (macro-code-run (^ 0))))
     (macro-force-vars (pred)
       (if (macro-true? pred)
           (let ((oper (macro-code-run (^ 1))))
             (macro-force-vars (oper)
               (if (##not (##procedure? oper))
                   (let ((args (##list pred)))
                     (##check-heap-limit)
                     (##first-argument ;; keep $code and rte in environment-map
                      (##raise-nonprocedure-operator-exception oper args $code rte)
                      $code
                      rte))
                   (##subproblem-apply1 $code rte oper pred))))
           (macro-code-run (^ 2)))))))

(define ##gen-cond-send
  (macro-make-gen (val1 val2 val3)
    (let ((stepper (##no-stepper)))
      (macro-make-code (if tail? ##cprc-cond-send-red ##cprc-cond-send-sub)
        cte
        src
        stepper
        (val1 val2 val3)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-reraise
  (macro-make-cprc
   (if (^ 0) ;; r7rs-guard?
       (##r7rs-reraise (macro-rte-ref rte 2) (macro-rte-ref rte 3))
       (##raise (macro-rte-ref rte 2)))))

(define ##gen-reraise
  (macro-make-gen (r7rs-guard?)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-reraise
        cte
        src
        stepper
        ()
        r7rs-guard?))))

(define ##cprc-guard
  (macro-make-cprc
   (if (^ 2) ;; r7rs-guard?
       (let* ((handler
               (lambda (exc cont)
                 (let* (($code (^ 1))
                        (rte (macro-make-rte rte exc exc cont)))
                   (##first-argument #f) ;; keep $code and rte are in environment-map
                   (##check-heap-limit)
                   (macro-code-run $code))))
              (thunk
               (lambda ()
                 (macro-code-run (^ 0)))))
         (##check-heap-limit)
         (##first-argument $code rte) ;; keep $code and rte are in environment-map
         (##r7rs-with-exception-catcher handler thunk))
       (let* ((handler
               (lambda (exc)
                 (let* (($code (^ 1))
                        (rte (macro-make-rte rte exc exc)))
                   (##first-argument #f) ;; keep $code and rte are in environment-map
                   (##check-heap-limit)
                   (macro-code-run $code))))
              (thunk
               (lambda ()
                 (macro-code-run (^ 0)))))
         (##check-heap-limit)
         (##first-argument $code rte) ;; keep $code and rte are in environment-map
         (##with-exception-catcher handler thunk)))))

(define ##gen-guard
  (macro-make-gen (body handler r7rs-guard?)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-guard
        cte
        src
        stepper
        (body handler)
        r7rs-guard?))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-or
  (macro-make-cprc
   (let ((pred (macro-code-run (^ 0))))
     (macro-force-vars (pred)
       (if (macro-true? pred)
           pred
           (macro-code-run (^ 1)))))))

(define ##gen-or
  (macro-make-gen (val1 val2)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-or cte src stepper (val1 val2)))))

(define ##cprc-and
  (macro-make-cprc
   (let ((pred (macro-code-run (^ 0))))
     (macro-force-vars (pred)
       (if (##not (macro-true? pred))
           pred
           (macro-code-run (^ 1)))))))

(define ##gen-and
  (macro-make-gen (val1 val2)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-and cte src stepper (val1 val2)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-case
  (macro-make-cprc
   (let ((selector (macro-code-run (^ 0))))
     (macro-force-vars (selector)
       (let* (($code (^ 1))
              (rte (macro-make-rte rte selector)))
         (##first-argument #f) ;; make sure $code and rte are in environment-map
         (##check-heap-limit)
         (macro-code-run $code))))))

(define ##gen-case
  (macro-make-gen (val1 val2)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-case cte src stepper (val1 val2)))))

(define ##cprc-case-list
  (macro-make-cprc
   (if (##case-memv (macro-rte-ref rte 1) (^ 2))
       (macro-code-run (^ 0))
       (macro-code-run (^ 1)))))

(define ##gen-case-list
  (macro-make-gen (cases val1 val2)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-case-list cte src stepper (val1 val2)
        cases))))

(define ##cprc-case-else
  (macro-make-cprc
   (macro-code-run (^ 0))))

(define ##gen-case-else
  (macro-make-gen (val)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-case-else cte src stepper (val)))))

(define ##cprc-case-send-red
  (macro-make-cprc
   (if (or (##not (^ 2))
           (##case-memv (macro-rte-ref rte 1) (^ 2)))
       (let* ((oper (macro-code-run (^ 0)))
              (arg (macro-rte-ref rte 1)))
         (macro-force-vars (oper)
           (if (##not (##procedure? oper))
               (let ((args (##list arg)))
                 (##check-heap-limit)
                 (##first-argument ;; keep $code and rte in environment-map
                  (##raise-nonprocedure-operator-exception oper args $code rte)
                  $code
                  rte))
           (macro-call-step! (oper arg)
             (oper arg)))))
       (macro-code-run (^ 1)))))

(define ##cprc-case-send-sub
  (macro-make-cprc
   (if (or (##not (^ 2))
           (##case-memv (macro-rte-ref rte 1) (^ 2)))
       (let* ((oper (macro-code-run (^ 0)))
              (arg (macro-rte-ref rte 1)))
         (macro-force-vars (oper)
           (if (##not (##procedure? oper))
               (let ((args (##list arg)))
                 (##check-heap-limit)
                 (##first-argument ;; keep $code and rte in environment-map
                  (##raise-nonprocedure-operator-exception oper args $code rte)
                  $code
                  rte))
           (##subproblem-apply1 $code rte oper arg))))
       (macro-code-run (^ 1)))))

(define ##gen-case-send
  (macro-make-gen (cases val1 val2)
    (let ((stepper (##no-stepper)))
      (macro-make-code (if tail? ##cprc-case-send-red ##cprc-case-send-sub)
        cte
        src
        stepper
        (val1 val2)
        cases))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-let
  (macro-make-cprc
   (let* ((ns (##fx- (macro-code-length $code) 2))
          (rec? (macro-code-ref $code (##fx+ ns 1)))
          (inner-rte (and rec?
                          (let ((inner-rte (macro-make-rte* rte ns)))
                            (##check-heap-limit)
                            inner-rte))))

     (define (run-body inner-rte)
       (let* (($code
               (^ 0))
              (rte
               (##first-argument ;; keep $code and rte in environment-map
                inner-rte
                rte)))
         (macro-code-run $code)))

     (if (##eq? rec? '*)

         (let loop1 ((i 1))
           (if (##fx<= i ns)
               (begin
                 (macro-rte-set! inner-rte
                                 i
                                 (let* (($code (macro-code-ref $code i))
                                        (rte inner-rte))
                                   (macro-code-run $code)))
                 (loop1 (##fx+ i 1)))
               (run-body inner-rte)))

         (let loop2 ((i 1)
                     (args '()))
           (if (##fx<= i ns)

               (let* ((arg
                       (let* (($code (macro-code-ref $code i))
                              (rte (or inner-rte rte)))
                         (macro-code-run $code)))
                      (new-args
                       (##cons arg args)))
                 (##check-heap-limit)
                 (loop2 (##fx+ i 1)
                        new-args))

               (let ((inner-rte
                      (or inner-rte
                          (let ((inner-rte (macro-make-rte* rte ns)))
                            (##check-heap-limit)
                            inner-rte))))
                 (let loop3 ((i ns)
                             (args args))
                   (if (##fx<= i 0)
                       (run-body inner-rte)
                       (begin
                         (macro-rte-set! inner-rte i (##car args))
                         (loop3 (##fx- i 1)
                                (##cdr args))))))))))))

(define ##gen-let
  (macro-make-gen (vars vals body rec?)
    (let* ((stepper
            (##no-stepper))
           (c
            (##make-code* ##cprc-let
                          cte
                          src
                          stepper
                          (##cons body vals)
                          1))
           (len
            (##length vals)))
      (macro-code-set! c (##fx+ len 1) rec?)
      c)))

(define ##cprc-let-values
  (macro-make-cprc
   (let* ((ns (##fx- (macro-code-length $code) 3))
          (patterns (macro-code-ref $code (##fx+ ns 1)))
          (rec? (macro-code-ref $code (##fx+ ns 2)))
          (inner-rte (and rec?
                          (let* ((nvars (##vector-ref patterns 0))
                                 (inner-rte (macro-make-rte* rte nvars)))
                            (##check-heap-limit)
                            inner-rte))))

     (define (wrong-number-of-values $code rte arg)
       (##first-argument ;; keep $code and rte in environment-map
        (##raise-wrong-number-of-values-exception arg)
        $code
        rte))

     (define (run-body inner-rte)
       (let* (($code
               (^ 0))
              (rte
               (##first-argument ;; keep $code and rte in environment-map
                inner-rte
                rte)))
         (macro-code-run $code)))

     (if (##eq? rec? '*)

         (let loop1 ((i 1)
                     (j 0))
           (if (##fx> i ns)

               (run-body inner-rte)

               (let* (($code-arg
                       (macro-code-ref $code i))
                      (rte-arg
                       inner-rte)
                      (arg
                       (let* (($code $code-arg)
                              (rte rte-arg))
                         (macro-code-run $code)))
                      (pattern
                       (##vector-ref patterns i)))
                 (if (##fx< pattern 0) ;; rest?
                     (if (##values? arg)

                         (if (##fx>= pattern (##fx- -1 (##values-length arg)))
                             (let loop2 ((k (##fx- (##values-length arg) 1))
                                         (rest '()))
                               (if (##fx>= k (##fx- -1 pattern))
                                   (let* ((x (##values-ref arg k))
                                          (new-rest (##cons x rest)))
                                     (##check-heap-limit)
                                     (loop2 (##fx- k 1)
                                            new-rest))
                                   (let ((j2 (##fx- j pattern)))
                                     (macro-rte-set! inner-rte j2 rest)
                                     (let loop3 ((k k)
                                                 (j (##fx- j2 1)))
                                       (if (##fx>= k 0)
                                           (let ((x (##values-ref arg k)))
                                             (macro-rte-set! inner-rte j x)
                                             (loop3 (##fx- k 1)
                                                    (##fx- j 1)))
                                           (loop1 (##fx+ i 1)
                                                  j2))))))
                             (wrong-number-of-values $code-arg rte-arg arg))

                         (let ((j2 (##fx- j pattern)))
                           (if (##fx= pattern -1) ;; var
                               (let ((x (##list arg)))
                                 (##check-heap-limit)
                                 (macro-rte-set! inner-rte j2 x)
                                 (loop1 (##fx+ i 1)
                                        j2))
                               (if (##fx= pattern -2) ;; (var . var)
                                   (begin
                                     (macro-rte-set! inner-rte j2 '())
                                     (macro-rte-set! inner-rte (##fx- j2 1) arg)
                                     (loop1 (##fx+ i 1)
                                            j2))
                                   (wrong-number-of-values $code-arg rte-arg arg)))))

                     (let ((j2 (##fx+ j pattern)))
                       (if (##values? arg)
                           (if (##fx= pattern (##values-length arg))
                               (let loop4 ((k (##fx- (##values-length arg) 1))
                                           (j j2))
                                 (if (##fx>= k 0)
                                     (let ((x (##values-ref arg k)))
                                       (macro-rte-set! inner-rte j x)
                                       (loop4 (##fx- k 1)
                                              (##fx- j 1)))
                                     (loop1 (##fx+ i 1)
                                            j2)))
                               (wrong-number-of-values $code-arg rte-arg arg))
                           (if (##fx= pattern 1) ;; (var)
                               (begin
                                 (macro-rte-set! inner-rte j2 arg)
                                 (loop1 (##fx+ i 1)
                                        j2))
                               (wrong-number-of-values $code-arg rte-arg arg))))))))

         (let loop5 ((i 1)
                     (n 0)
                     (args '()))
           (if (##fx<= i ns)

               (let* (($code-arg
                       (macro-code-ref $code i))
                      (rte-arg
                       (or inner-rte rte))
                      (arg
                       (let* (($code $code-arg)
                              (rte rte-arg))
                         (macro-code-run $code)))
                      (pattern
                       (##vector-ref patterns i))
                      (new-args
                       (##cons arg args)))
                 (##check-heap-limit)
                 (if (##fx< pattern 0) ;; rest?
                     (if (if (##values? arg)
                             (##fx>= pattern (##fx- -1 (##values-length arg)))
                             (or (##fx= pattern -1)   ;; var
                                 (##fx= pattern -2))) ;; (var . var)
                         (loop5 (##fx+ i 1)
                                (##fx- n pattern)
                                new-args)
                         (wrong-number-of-values $code-arg rte-arg arg))
                     (if (if (##values? arg)
                             (##fx= pattern (##values-length arg))
                             (##fx= pattern 1)) ;; (var)
                         (loop5 (##fx+ i 1)
                                (##fx+ n pattern)
                                new-args)
                         (wrong-number-of-values $code-arg rte-arg arg))))

               (let ((inner-rte
                      (or inner-rte
                          (let* ((nvars (##vector-ref patterns 0))
                                 (inner-rte (macro-make-rte* rte nvars)))
                            (##check-heap-limit)
                            inner-rte))))
                 (let loop6 ((i ns)
                             (j n)
                             (args args))
                   (if (##fx<= i 0)

                       (run-body inner-rte)

                       (let* ((arg
                               (##car args))
                              (pattern
                               (##vector-ref patterns i)))
                         (if (##fx< pattern 0)
                             (if (##values? arg)
                                 (let loop7 ((k (##fx- (##values-length arg) 1))
                                             (rest '()))
                                   (if (##fx>= k (##fx- -1 pattern))
                                       (let* ((x (##values-ref arg k))
                                              (new-rest (##cons x rest)))
                                         (##check-heap-limit)
                                         (loop7 (##fx- k 1)
                                                new-rest))
                                       (begin
                                         (macro-rte-set! inner-rte j rest)
                                         (let loop8 ((k k)
                                                     (j (##fx- j 1)))
                                           (if (##fx>= k 0)
                                               (let ((x (##values-ref arg k)))
                                                 (macro-rte-set! inner-rte j x)
                                                 (loop8 (##fx- k 1)
                                                        (##fx- j 1)))
                                               (loop6 (##fx- i 1)
                                                      j
                                                      (##cdr args)))))))
                                 (if (##fx= pattern -1)
                                     (let ((x (##list arg)))
                                       (##check-heap-limit)
                                       (macro-rte-set! inner-rte j x)
                                       (loop6 (##fx- i 1)
                                              (##fx- j 1)
                                              (##cdr args)))
                                     (begin
                                       (macro-rte-set! inner-rte j '())
                                       (macro-rte-set! inner-rte (##fx- j 1) arg)
                                       (loop6 (##fx- i 1)
                                              (##fx- j 2)
                                              (##cdr args)))))
                             (if (##values? arg)
                                 (let loop9 ((k (##fx- (##values-length arg) 1))
                                             (j j))
                                   (if (##fx>= k 0)
                                       (let ((x (##values-ref arg k)))
                                         (macro-rte-set! inner-rte j x)
                                         (loop9 (##fx- k 1)
                                                (##fx- j 1)))
                                       (loop6 (##fx- i 1)
                                              j
                                              (##cdr args))))
                                 (begin
                                   (macro-rte-set! inner-rte j arg)
                                   (loop6 (##fx- i 1)
                                          (##fx- j 1)
                                          (##cdr args)))))))))))))))

(define ##gen-let-values
  (macro-make-gen (vars vals body patterns rec?)
    (let* ((stepper
            (##no-stepper))
           (c
            (##make-code* ##cprc-let-values
                          cte
                          src
                          stepper
                          (##cons body vals)
                          2))
           (len
            (##length vals)))
      (macro-code-set! c (##fx+ len 1) patterns)
      (macro-code-set! c (##fx+ len 2) rec?)
      c)))

(define ##cprc-loc-def-vals
  (macro-make-cprc
   (let* ((vals (macro-code-run (^ 0)))
          (pattern (^ 1))
          (over (^ 2)))

     (define (wrong-number-of-values $code rte vals)
       (##first-argument ;; keep $code and rte in environment-map
        (##raise-wrong-number-of-values-exception vals)
        $code
        rte))

     (define (done $code rte)
       (##first-argument ;; keep $code and rte in environment-map
        (##void)
        $code
        rte))

     (cond ((##fx< pattern 0) ;; rest?

            (if (##values? vals)

                (begin

                  (if (##fx< (##values-length vals)
                             (##fx- -1 pattern))
                      (wrong-number-of-values $code rte vals))

                  (macro-rte-set! rte (##fx- over 1) (##values->list vals (##fx- -1 pattern)))

                  (let loop ((i (##fx- -2 pattern)))
                    (if (##fx< i 0)
                        (done $code rte)
                        (begin
                          (macro-rte-set! rte
                                          (##fx+ (##fx+ over pattern) i)
                                          (##values-ref vals i))
                          (loop (##fx- i 1))))))

                (cond ((##fx= pattern -1)
                       (macro-rte-set! rte (##fx- over 1) (##list vals))
                       (##check-heap-limit)
                       (done $code rte))
                      ((##fx= pattern -2)
                       (macro-rte-set! rte (##fx- over 2) vals)
                       (macro-rte-set! rte (##fx- over 1) '())
                       (done $code rte))
                      (else
                       (wrong-number-of-values $code rte vals)))))

           ((##fx= pattern 1)

            (if (##values? vals)
                (wrong-number-of-values $code rte vals))

            (macro-rte-set! rte (##fx- over 1) vals)
            (done $code rte))

           (else

            (if (##not (and (##values? vals)
                            (##fx= pattern (##values-length vals))))
                (wrong-number-of-values $code rte vals))

            (let loop ((i (##fx- pattern 1)))
              (if (##fx< i 0)
                  (done $code rte)
                  (begin
                    (macro-rte-set! rte
                                    (##fx+ (##fx- over pattern) i)
                                    (##values-ref vals i))
                    (loop (##fx- i 1))))))))))

(define ##gen-loc-def-vals
  (macro-make-gen (vals pattern over)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-loc-def-vals cte src stepper (vals)
        pattern
        over))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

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
                        (let* (($code (^ 0))
                               (rte (macro-make-rte rte proc)))
                          (##first-argument #f) ;; make sure $code and rte are in environment-map
                          (##check-heap-limit)
                          (macro-code-run $code))))

                 (let ((entry-hook (^ 1)))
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
                        (let* (($code (^ 0))
                               (rte (macro-make-rte rte proc arg1)))
                          (##first-argument #f) ;; make sure $code and rte are in environment-map
                          (##check-heap-limit)
                          (macro-code-run $code))))

                 (let ((entry-hook (^ 1)))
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


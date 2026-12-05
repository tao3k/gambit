;;;----------------------------------------------------------------------------

(define ##cprc-top
  (macro-make-cprc
   (let* (($code (^ 0))
          (rte (macro-make-rte rte #f)))
     (##first-argument #f) ;; make sure $code and rte are in environment-map
     (##check-heap-limit)
     (macro-code-run $code))))

(define ##gen-top
  (macro-make-gen (val)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-top cte src stepper (val)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-cst
  (macro-make-cprc
   (macro-constant-step! ()
     (^ 0))))

(define ##gen-cst
  (macro-make-gen (val)
    (let ((stepper (##current-stepper)))
      (macro-make-code ##cprc-cst cte src stepper ()
        val))))

(define ##gen-cst-no-step
  (macro-make-gen (val)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-cst cte src stepper ()
        val))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-loc-ref-0-1
  (macro-make-cprc
   (macro-reference-step! ()
     (macro-rte-ref rte 1))))

(define ##cprc-loc-ref-0-2
  (macro-make-cprc
   (macro-reference-step! ()
     (macro-rte-ref rte 2))))

(define ##cprc-loc-ref-0-3
  (macro-make-cprc
   (macro-reference-step! ()
     (macro-rte-ref rte 3))))

(define ##cprc-loc-ref-1-1
  (macro-make-cprc
   (macro-reference-step! ()
     (macro-rte-ref (macro-rte-up rte) 1))))

(define ##cprc-loc-ref-1-2
  (macro-make-cprc
   (macro-reference-step! ()
     (macro-rte-ref (macro-rte-up rte) 2))))

(define ##cprc-loc-ref-1-3
  (macro-make-cprc
   (macro-reference-step! ()
     (macro-rte-ref (macro-rte-up rte) 3))))

(define ##cprc-loc-ref-2-1
  (macro-make-cprc
   (macro-reference-step! ()
     (macro-rte-ref (macro-rte-up (macro-rte-up rte)) 1))))

(define ##cprc-loc-ref-2-2
  (macro-make-cprc
   (macro-reference-step! ()
     (macro-rte-ref (macro-rte-up (macro-rte-up rte)) 2))))

(define ##cprc-loc-ref-2-3
  (macro-make-cprc
   (macro-reference-step! ()
     (macro-rte-ref (macro-rte-up (macro-rte-up rte)) 3))))

(define ##cprc-loc-ref
  (macro-make-cprc
   (macro-reference-step! ()
     (let ((up (^ 0)))
       (let loop ((e rte) (i up))
         (if (##fx< 0 i)
             (loop (macro-rte-up e) (##fx- i 1))
             (macro-rte-ref e (^ 1))))))))

(define ##gen-loc-ref-aux
  (macro-make-gen (stepper up over)
    (case up
      ((0)
       (case over
         ((1)  (macro-make-code ##cprc-loc-ref-0-1 cte src stepper ()))
         ((2)  (macro-make-code ##cprc-loc-ref-0-2 cte src stepper ()))
         ((3)  (macro-make-code ##cprc-loc-ref-0-3 cte src stepper ()))
         (else (macro-make-code ##cprc-loc-ref     cte src stepper ()
                 up
                 over))))
      ((1)
       (case over
         ((1)  (macro-make-code ##cprc-loc-ref-1-1 cte src stepper ()))
         ((2)  (macro-make-code ##cprc-loc-ref-1-2 cte src stepper ()))
         ((3)  (macro-make-code ##cprc-loc-ref-1-3 cte src stepper ()))
         (else (macro-make-code ##cprc-loc-ref     cte src stepper ()
                 up
                 over))))
      ((2)
       (case over
         ((1)  (macro-make-code ##cprc-loc-ref-2-1 cte src stepper ()))
         ((2)  (macro-make-code ##cprc-loc-ref-2-2 cte src stepper ()))
         ((3)  (macro-make-code ##cprc-loc-ref-2-3 cte src stepper ()))
         (else (macro-make-code ##cprc-loc-ref     cte src stepper ()
                 up
                 over))))
      (else
       (macro-make-code ##cprc-loc-ref cte src stepper ()
         up
         over)))))

(define ##cprc-loc-ref-box
  (macro-make-cprc
   (macro-reference-step! ()
     (let ((up (^ 0)))
       (let loop ((e rte) (i up))
         (if (##fx< 0 i)
             (loop (macro-rte-up e) (##fx- i 1))
             (##unbox (macro-rte-ref e (^ 1)))))))))

(define ##gen-loc-ref-box
  (macro-make-gen (stepper up over)
    (macro-make-code ##cprc-loc-ref-box cte src stepper ()
      up
      over)))

(define ##gen-loc-ref
  (macro-make-gen (var up over)
    (let ((stepper (##current-stepper)))
      (if (and (##var-c? var) (##var-c-boxed? var))
          (macro-gen ##gen-loc-ref-box src stepper up over)
          (macro-gen ##gen-loc-ref-aux src stepper up over)))))

(define ##gen-loc-ref-no-step
  (macro-make-gen (up over)
    (let ((stepper (##no-stepper)))
      (macro-gen ##gen-loc-ref-aux src stepper up over))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-glo-ref
  (macro-make-cprc
   (macro-reference-step! ()
     (let ((val (glo-access-ref (^ 0))))
       (if (macro-unbound? val)
           (##first-argument ;; keep $code and rte in environment-map
            (##raise-unbound-global-exception $code rte (^ 0))
            $code
            rte)
           val)))))

(define ##gen-glo-ref
  (macro-make-gen (ind)
    (let ((stepper (##current-stepper)))
      (macro-make-code ##cprc-glo-ref cte src stepper ()
        ind))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-loc-set
  (macro-make-cprc
   (let ((val (macro-code-run (^ 0))))
     (macro-set!-step! (val)
       (let ((up (^ 1)))
         (let loop ((e rte) (i up))
           (if (##fx< 0 i)
               (loop (macro-rte-up e) (##fx- i 1))
               (begin
                 (macro-rte-set! e (^ 2) val)
                 (##void)))))))))

(define ##cprc-loc-set-box
  (macro-make-cprc
   (let ((val (macro-code-run (^ 0))))
     (macro-set!-step! (val)
       (let ((up (^ 1)))
         (let loop ((e rte) (i up))
           (if (##fx< 0 i)
               (loop (macro-rte-up e) (##fx- i 1))
               (begin
                 (##set-box! (macro-rte-ref e (^ 2)) val)
                 (##void)))))))))

(define ##gen-loc-set
  (macro-make-gen (var up over val)
    (let ((stepper (##current-stepper)))
      (if (and (##var-c? var) (##var-c-boxed? var))
          (macro-make-code ##cprc-loc-set-box cte src stepper (val)
            up
            over)
          (macro-make-code ##cprc-loc-set cte src stepper (val)
            up
            over)))))

(define ##cprc-glo-set
  (macro-make-cprc
   (let ((val (macro-code-run (^ 0))))
     (macro-set!-step! (val)
       (if (macro-unbound? (glo-access-ref (^ 1)))
           (##first-argument ;; keep $code and rte in environment-map
            (##raise-unbound-global-exception $code rte (^ 1))
            $code
            rte)
           (begin
             (glo-access-set! (^ 1) val)
             (##void)))))))

(define ##gen-glo-set
  (macro-make-gen (ind val)
    (let ((stepper (##current-stepper)))
      (macro-make-code ##cprc-glo-set cte src stepper (val)
        ind))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-glo-def
  (macro-make-cprc
   (let ((val (macro-code-run (^ 0))))
     (macro-define-step! (val)
       (begin
         (glo-access-set! (^ 1) val)
         (##void))))))

(define ##gen-glo-def
  (macro-make-gen (ind val)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-glo-def cte src stepper (val)
        ind))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-glo-define-values
  (macro-make-cprc
   (let ((vals (macro-code-run (^ 0))))
     (macro-define-step! (vals)
       (let ((inds (^ 1)))
         (if (##values? vals)

             (let ((len (##values-length vals)))
               (if (##fx= len (##vector-length inds))
                   (let loop ((i (##fx- len 1)))
                     (if (##fx>= i 0)
                         (begin
                           (glo-access-set!
                            (##vector-ref inds i)
                            (##values-ref vals i))
                           (loop (##fx- i 1)))
                         (##void)))
                   (##raise-wrong-number-of-values-exception vals)))

             (if (##fx= 1 (##vector-length inds))
                 (begin
                   (glo-access-set!
                    (##vector-ref inds 0)
                    vals)
                   (##void))
                 (##raise-wrong-number-of-values-exception vals))))))))

(define ##gen-glo-define-values
  (macro-make-gen (inds vals)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-glo-define-values cte src stepper (vals)
        inds))))

(define ##cprc-glo-define-values-rest
  (macro-make-cprc
   (let ((vals (macro-code-run (^ 0))))
     (macro-define-step! (vals)
       (let ((inds (^ 1)))
         (if (##values? vals)

             (let ((len (##values-length vals))
                   (n-1 (##fx- (##vector-length inds) 1)))
               (if (##fx>= len n-1)
                   (let loop1 ((i (##fx- len 1)) (rest '()))
                     (if (##fx>= i n-1)
                         (loop1 (##fx- i 1)
                                (##cons (##values-ref vals i) rest))
                         (begin
                           (glo-access-set!
                            (##vector-ref inds n-1)
                            rest)
                           (let loop2 ((i i))
                             (if (##fx>= i 0)
                                 (begin
                                   (glo-access-set!
                                    (##vector-ref inds i)
                                    (##values-ref vals i))
                                   (loop2 (##fx- i 1)))
                                 (##void))))))
                   (##raise-wrong-number-of-values-exception vals)))

             (if (##fx= 1 (##vector-length inds))
                 (begin
                   (glo-access-set!
                    (##vector-ref inds 0)
                    (##list vals))
                   (##void))
                 (if (##fx= 2 (##vector-length inds))
                     (begin
                       (glo-access-set!
                        (##vector-ref inds 0)
                        vals)
                       (glo-access-set!
                        (##vector-ref inds 1)
                        '())
                       (##void))
                     (##raise-wrong-number-of-values-exception vals)))))))))

(define ##gen-glo-define-values-rest
  (macro-make-gen (inds vals)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-glo-define-values-rest cte src stepper (vals)
        inds))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-loc-define-values
  (macro-make-cprc
   (let ((vals (macro-code-run (^ 0))))
     (macro-define-step! (vals)
       (let ((overs (^ 1)))
         (if (##values? vals)
             (let ((len (##values-length vals)))
               (if (##fx= len (##vector-length overs))
                   (if (##fx= len 0)
                       (##void)
                       (let ((len-1 (##fx- len 1)))
                         (let loop ((i 0))
                           (if (##fx< i len-1)
                               (begin
                                 (macro-rte-set! rte
                                                 (##vector-ref overs i)
                                                 (##values-ref vals i))
                                 (loop (##fx+ i 1)))
                               (##values-ref vals i)))))
                   (##raise-wrong-number-of-values-exception vals)))
             (if (##fx= 1 (##vector-length overs))
                 vals
                 (##raise-wrong-number-of-values-exception vals))))))))

(define ##gen-loc-define-values-no-step
  (macro-make-gen (overs vals)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-loc-define-values cte src stepper (vals)
        overs))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-if2
  (macro-make-cprc
   (let ((pred (macro-code-run (^ 0))))
     (macro-force-vars (pred)
       (if (macro-true? pred)
           (macro-code-run (^ 1))
           (##void))))))

(define ##gen-if2
  (macro-make-gen (pre con)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-if2 cte src stepper (pre con)))))

(define ##cprc-if3
  (macro-make-cprc
   (let ((pred (macro-code-run (^ 0))))
     (macro-force-vars (pred)
       (if (macro-true? pred)
           (macro-code-run (^ 1))
           (macro-code-run (^ 2)))))))

(define ##gen-if3
  (macro-make-gen (pre con alt)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-if3 cte src stepper (pre con alt)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-seq
  (macro-make-cprc
   (begin
     (macro-code-run (^ 0))
     (macro-code-run (^ 1)))))

(define ##gen-seq
  (macro-make-gen (val1 val2)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-seq cte src stepper (val1 val2)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-quasi-list->vector
  (macro-make-cprc
   (##quasi-list->vector
    (##first-argument ;; keep $code and rte in environment-map
     (macro-code-run (^ 0))
     $code
     rte))))

(define ##gen-quasi-list->vector
  (macro-make-gen (val)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-quasi-list->vector cte src stepper (val)))))

(define ##cprc-quasi-append
  (macro-make-cprc
   (let* ((val1
           (macro-code-run (^ 0)))
          (val2
           (macro-code-run (^ 1))))
     (##first-argument $code rte) ;; keep $code and rte in environment-map
     (##quasi-append val1 val2))))

(define ##gen-quasi-append
  (macro-make-gen (val1 val2)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-quasi-append cte src stepper (val1 val2)))))

(define ##cprc-quasi-cons
  (macro-make-cprc
   (let* ((val1
           (macro-code-run (^ 0)))
          (val2
           (macro-code-run (^ 1)))
          (result
           (##quasi-cons val1 val2)))
     (##check-heap-limit)
     (##first-argument result $code rte)))) ;; keep $code and rte in environment-map

(define ##gen-quasi-cons
  (macro-make-gen (val1 val2)
    (let ((stepper (##no-stepper)))
      (macro-make-code ##cprc-quasi-cons cte src stepper (val1 val2)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##cprc-cond-if
  (macro-make-cprc
   (let ((pred (macro-code-run (^ 0))))
     (macro-force-vars (pred)
       (if (macro-true? pred)
           (macro-code-run (^ 1))
           (macro-code-run (^ 2)))))))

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

     (define (wrong-number-of-values arg)
       (##first-argument ;; keep $code and rte in environment-map
        (##raise-wrong-number-of-values-exception arg $code rte)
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

               (let* ((arg
                       (let* (($code (macro-code-ref $code i))
                              (rte inner-rte))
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
                             (wrong-number-of-values arg))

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
                                   (wrong-number-of-values arg)))))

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
                               (wrong-number-of-values arg))
                           (if (##fx= pattern 1) ;; (var)
                               (begin
                                 (macro-rte-set! inner-rte j2 arg)
                                 (loop1 (##fx+ i 1)
                                        j2))
                               (wrong-number-of-values arg))))))))

         (let loop5 ((i 1)
                     (n 0)
                     (args '()))
           (if (##fx<= i ns)

               (let* ((arg
                       (let* (($code (macro-code-ref $code i))
                              (rte (or inner-rte rte)))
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
                         (wrong-number-of-values arg))
                     (if (if (##values? arg)
                             (##fx= pattern (##values-length arg))
                             (##fx= pattern 1)) ;; (var)
                         (loop5 (##fx+ i 1)
                                (##fx+ n pattern)
                                new-args)
                         (wrong-number-of-values arg))))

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

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -


;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;; Semantics-preserving guarded interpreter fast paths.
;;; Every fast path validates entry hooks, dynamic steppers, global binding
;;; identity (via ##global-var-primitive-ref), fixnum types and bounds, and
;;; falls back or deoptimizes with a freshly materialized RTE at every poll.

(define ##eval-gv-gt  (##make-global-var '>))
(define ##eval-gv-ge  (##make-global-var '>=))
(define ##eval-gv-lt  (##make-global-var '<))
(define ##eval-gv-le  (##make-global-var '<=))
(define ##eval-gv-eq  (##make-global-var '=))
(define ##eval-gv-sub (##make-global-var '-))
(define ##eval-gv-add (##make-global-var '+))
(define ##eval-gv-vinc (##make-global-var '##vector-inc!))
(define ##eval-gv-tspec (##make-global-var 'thread-specific))
(define ##eval-gv-cthr (##make-global-var 'current-thread))

(##define-macro (macro-eval-prim-eq? gv prim)
  `(##eq? (glo-access-ref ,gv) ,prim))

(##define-macro (macro-eval-steppers-inactive? pairs)
  `(let ((___p ,pairs))
     (let ___loop ((___i (##fx- (##vector-length ___p) 2)))
       (if (##fx< ___i 0)
           #t
           (if (##vector-ref (##vector-ref ___p ___i)
                             (##vector-ref ___p (##fx+ ___i 1)))
               #f
               (___loop (##fx- ___i 2)))))))

(##define-macro (macro-eval-read-var-ref outer-rte proc arg1 desc)
  `(let* ((___d ,desc)
          (___up (##vector-ref ___d 0)))
     (cond ((##fx= ___up -1) (##vector-ref ___d 1))
           ((##fx= ___up -2) (glo-access-ref (##vector-ref ___d 1)))
           ((##fx= ___up 0)
            (if (##fx= (##vector-ref ___d 1) 2) ,arg1 ,proc))
           (else
            (let ___loop ((___e ,outer-rte) (___i (##fx- ___up 1)))
              (if (##fx> ___i 0)
                  (___loop (macro-rte-up ___e) (##fx- ___i 1))
                  (let ((___val (macro-rte-ref ___e (##vector-ref ___d 1))))
                    (if (##vector-ref ___d 2)
                        (##unbox ___val)
                        ___val))))))))

(define (##eval-prim-binding gv)
  (let ((prim (##global-var-primitive-ref gv)))
    (if (macro-unbound? prim) #f prim)))

(define (##eval-dedup-steppers raw)
  (let ((len (##vector-length raw)))
    (let loop ((i 0) (acc '()))
      (if (##fx>= i len)
          (##list->vector acc)
          (let ((st (##vector-ref raw i))
                (idx (##vector-ref raw (##fx+ i 1))))
            (let dup? ((p acc))
              (if (##null? p)
                  (loop (##fx+ i 2) (##cons st (##cons idx acc)))
                  (if (and (##eq? (##car p) st)
                           (##fx= (##cadr p) idx))
                      (loop (##fx+ i 2) acc)
                      (dup? (##cddr p))))))))))

(define (##eval-analyze-var-ref c)
  ;; Returns #(up over boxed?) for local ref valid in a req1 frame
  ;; (up = 0 => unboxed over in {1, 2}; up >= 1 => over >= 1),
  ;; #(-1 val #f) for constant, #(-2 gv #f) for global ref, or #f.
  (if (and (##vector? c) (##fx>= (##vector-length c) 5))
      (let ((cprc (macro-code-cprc c)))
        (cond ((##eq? cprc ##cprc-loc-ref-0-1) (##vector 0 1 #f))
              ((##eq? cprc ##cprc-loc-ref-0-2) (##vector 0 2 #f))
              ((##eq? cprc ##cprc-loc-ref-1-1) (##vector 1 1 #f))
              ((##eq? cprc ##cprc-loc-ref-1-2) (##vector 1 2 #f))
              ((##eq? cprc ##cprc-loc-ref-1-3) (##vector 1 3 #f))
              ((##eq? cprc ##cprc-loc-ref-2-1) (##vector 2 1 #f))
              ((##eq? cprc ##cprc-loc-ref-2-2) (##vector 2 2 #f))
              ((##eq? cprc ##cprc-loc-ref-2-3) (##vector 2 3 #f))
              ((##eq? cprc ##cprc-loc-ref)
               (let ((up (macro-code-ref c 0))
                     (over (macro-code-ref c 1)))
                 (if (and (##fixnum? up)
                          (##fixnum? over)
                          (##fx>= over 1)
                          (or (##fx> up 0)
                              (and (##fx= up 0) (##fx<= over 2))))
                     (##vector up over #f)
                     #f)))
              ((##eq? cprc ##cprc-loc-ref-box)
               (let ((up (macro-code-ref c 0))
                     (over (macro-code-ref c 1)))
                 (if (and (##fixnum? up)
                          (##fixnum? over)
                          (##fx> up 0)
                          (##fx>= over 1))
                     (##vector up over #t)
                     #f)))
              ((##eq? cprc ##cprc-cst)
               (##vector -1 (macro-code-ref c 0) #f))
              ((##eq? cprc ##cprc-glo-ref)
               (##vector -2 (macro-code-ref c 0) #f))
              (else #f)))
      #f))

(define (##eval-var-ref-step-idx c)
  (if (##eval-code-match? c ##cprc-cst) 7 6))

(define ##eval-countdown-run-gt-sub
  (let ()
    (##declare (not inline) (not interrupts-enabled) (fixnum) (not safe))
    (lambda (n k-lo k-step)
      (##c-code "
        ___WORD n = ___INT(___ARG1);
        ___WORD klo = ___INT(___ARG2);
        ___WORD kstep = ___INT(___ARG3);
        while (n > klo) {
          int rem = 512;
          do { n -= kstep; } while (--rem > 0 && n > klo);
          if (___STACK_TRIPPED) break;
        }
        ___RESULT = ___FIX(n);
      " n k-lo k-step))))

(define ##eval-countdown-run-ge-sub
  (let ()
    (##declare (not inline) (not interrupts-enabled) (fixnum) (not safe))
    (lambda (n k-lo k-step)
      (##c-code "
        ___WORD n = ___INT(___ARG1);
        ___WORD klo = ___INT(___ARG2);
        ___WORD kstep = ___INT(___ARG3);
        while (n >= klo) {
          int rem = 512;
          do { n -= kstep; } while (--rem > 0 && n >= klo);
          if (___STACK_TRIPPED) break;
        }
        ___RESULT = ___FIX(n);
      " n k-lo k-step))))

(define (##eval-code-match? c cprc)
  (and (##vector? c)
       (##fx>= (##vector-length c) 5)
       (##eq? (macro-code-cprc c) cprc)))

(define (##eval-loc-ref-kind c)
  (and (##vector? c)
       (##fx>= (##vector-length c) 5)
       (let ((cprc (macro-code-cprc c)))
         (cond ((##eq? cprc ##cprc-loc-ref-0-1) 1)
               ((##eq? cprc ##cprc-loc-ref-0-2) 2)
               ((##eq? cprc ##cprc-loc-ref-0-3) 3)
               ((##eq? cprc ##cprc-loc-ref-1-1) 11)
               ((##eq? cprc ##cprc-loc-ref-1-2) 12)
               ((##eq? cprc ##cprc-loc-ref-1-3) 13)
               (else #f)))))

(define (##eval-read-loc-kind rte kind)
  (cond ((##fx= kind 2) (macro-rte-ref rte 2))
        ((##fx= kind 1) (macro-rte-ref rte 1))
        ((##fx= kind 3) (macro-rte-ref rte 3))
        ((##fx= kind 11) (macro-rte-ref (macro-rte-up rte) 1))
        ((##fx= kind 12) (macro-rte-ref (macro-rte-up rte) 2))
        (else (macro-rte-ref (macro-rte-up rte) 3))))

(define (##eval-analyze-req0-fast-plan body)
  ;; Recognize (##vector-inc! (thread-specific (current-thread)) k)
  (if (##eval-code-match? body ##cprc-app2-red)
      (let ((op (macro-code-ref body 0))
            (a1 (macro-code-ref body 1))
            (a2 (macro-code-ref body 2)))
        (if (and (##eval-code-match? op ##cprc-glo-ref)
                 (##eq? (macro-code-ref op 0) ##eval-gv-vinc)
                 (##eval-code-match? a2 ##cprc-cst)
                 (let ((k (macro-code-ref a2 0)))
                   (and (##fixnum? k) (##fx>= k 0)))
                 (##eval-code-match? a1 ##cprc-app1-sub))
            (let ((m-op (macro-code-ref a1 0))
                  (m-arg (macro-code-ref a1 1)))
              (if (and (##eval-code-match? m-op ##cprc-glo-ref)
                       (##eq? (macro-code-ref m-op 0) ##eval-gv-tspec)
                       (##eval-code-match? m-arg ##cprc-app0-sub))
                  (let ((i-op (macro-code-ref m-arg 0)))
                    (if (and (##eval-code-match? i-op ##cprc-glo-ref)
                             (##eq? (macro-code-ref i-op 0) ##eval-gv-cthr))
                        (let ((p0 (##eval-prim-binding (macro-code-ref op 0)))
                              (p1 (##eval-prim-binding (macro-code-ref m-op 0)))
                              (p2 (##eval-prim-binding (macro-code-ref i-op 0))))
                          (if (and p0 p1 p2)
                              (##vector
                               (macro-code-ref op 0)
                               (macro-code-ref m-op 0)
                               (macro-code-ref i-op 0)
                               (macro-code-ref a2 0)
                               (##eval-dedup-steppers
                                (##vector
                                 (macro-code-stepper body) 1
                                 (macro-code-stepper op) 6
                                 (macro-code-stepper a1) 1
                                 (macro-code-stepper m-op) 6
                                 (macro-code-stepper m-arg) 1
                                 (macro-code-stepper i-op) 6
                                 (macro-code-stepper a2) 7))
                               p0 p1 p2)
                              #f))
                        #f))
                  #f))
            #f))
      #f))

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


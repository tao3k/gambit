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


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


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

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

(define (##comp-vals cte src lst)
  (if (##pair? lst)
      (##cons (##comp-subexpr cte (##sourcify (##car lst) src) #f)
              (##comp-vals cte src (##cdr lst)))
      '()))

(define (##extract-bindings src bindings-src binding-style allow-dups?)

  ;; binding-style can be:
  ;;
  ;; #f     simple var-value syntax e.g. (let ((a X) (b Y)) ...)
  ;; #t     variables in a sequence e.g. (let ((a b c X) (d Y)) ...)
  ;; list   variables in a list e.g. (let-values (((a b c) X) ((d . e) Y)) ...)
  ;; step   variable + value + optional step e.g. (do ((i 0 (+ i 1))) ...)

  (define (ill-formed-binding-list)
    (##raise-expression-parsing-exception
     'ill-formed-binding-list
     bindings-src))

  (define (duplicate-variable-binding src)
    (##raise-expression-parsing-exception
     'duplicate-variable-binding
     src))

  (let loop1 ((lst1 (##source-code bindings-src))
              (rev-bindings '())
              (seen '()))

    (cond ((##null? lst1)
           (##reverse rev-bindings))

          ((##pair? lst1)
           (let* ((binding-src
                   (##sourcify (##car lst1) src))
                  (binding
                   (##source-code binding-src))
                  (len-binding
                   (##proper-length binding)))

             (cond ((##eq? binding-style 'step)
                    (case len-binding
                      ((2 3)
                       (let* ((var-src
                               (##sourcify (##car binding) binding-src))
                              (var
                               (##source-code var-src)))
                         (##variable var-src)
                         (if (##memq var seen)
                             (duplicate-variable-binding var-src)
                             (loop1 (##cdr lst1)
                                    (##cons (##cons var (##cdr binding))
                                            rev-bindings)
                                    (##cons var seen)))))
                      (else
                       (ill-formed-binding-list))))

                   ((##eq? binding-style 'list)
                    (if (##eqv? 2 len-binding)
                        (let* ((vars-src
                                (##sourcify (##car binding) binding-src))
                               (vars
                                (##source-code vars-src)))
                          (if (or (##pair? vars)
                                  (##null? vars))
                              (let loop2 ((lst2 vars)
                                          (n 0)
                                          (rev-vars '())
                                          (seen (if allow-dups? '() seen)))
                                (cond ((##null? lst2)
                                       (loop1 (##cdr lst1)
                                              (##cons
                                               (##cons
                                                (##cons n
                                                        (##reverse rev-vars))
                                                (##cadr binding))
                                               rev-bindings)
                                              seen))
                                      ((##pair? lst2)
                                       (let* ((var-src
                                               (##sourcify (##car lst2)
                                                           vars-src))
                                              (var
                                               (##source-code var-src))
                                              (rest
                                               (##cdr lst2)))
                                         (##variable var-src)
                                         (if (##memq var seen)
                                             (duplicate-variable-binding
                                              var-src)
                                             (loop2 rest
                                                    (##fx+ n 1)
                                                    (##cons var rev-vars)
                                                    (##cons var seen)))))
                                      (else
                                       (let* ((var-src
                                               (##sourcify lst2 binding-src))
                                              (var
                                               (##source-code var-src)))
                                         (##variable var-src)
                                         (if (##memq var seen)
                                             (duplicate-variable-binding
                                              var-src)
                                             (loop1 (##cdr lst1)
                                                    (##cons
                                                     (##cons
                                                      (##cons (##fx- -1 n)
                                                              (##reverse
                                                               (##cons var
                                                                       rev-vars)))
                                                             (##cadr binding))
                                                     rev-bindings)
                                                    (##cons var seen)))))))
                              (let* ((var-src
                                      vars-src)
                                     (var
                                      (##source-code var-src)))
                                (##variable var-src)
                                (if (##memq var seen)
                                    (duplicate-variable-binding
                                     var-src)
                                    (loop1 (##cdr lst1)
                                           (##cons
                                            (##cons
                                             (##cons -1
                                                     (##list var))
                                             (##cadr binding))
                                            rev-bindings)
                                           (##cons var seen))))))
                        (ill-formed-binding-list)))

                   (else
                    (if (if binding-style
                            (and len-binding (##fx>= len-binding 2))
                            (##eqv? 2 len-binding))
                        (let loop3 ((lst2 binding)
                                    (n 0)
                                    (rev-vars '())
                                    (seen (if allow-dups? '() seen)))
                          (if (##not (##pair? lst2))
                              (ill-formed-binding-list)
                              (let ((first-src
                                     (##sourcify (##car lst2) binding-src))
                                    (rest
                                     (##cdr lst2)))
                                (if (##null? rest)
                                    (if (or (##not (##eq? binding-style #f))
                                            (and (##pair? rev-vars)
                                                 (##null? (##cdr rev-vars))))
                                        (loop1 (##cdr lst1)
                                               (##cons
                                                (##cons
                                                 (##cons n
                                                         (##reverse rev-vars))
                                                 first-src)
                                                rev-bindings)
                                               seen)
                                        (ill-formed-binding-list))
                                    (let ((first
                                           (##source-code first-src)))
                                      (##variable first-src)
                                      (if (##memq first seen)
                                          (duplicate-variable-binding first-src)
                                          (loop3 rest
                                                 (##fx+ n 1)
                                                 (##cons first rev-vars)
                                                 (##cons first seen))))))))
                        (ill-formed-binding-list))))))

          (else
           (ill-formed-binding-list)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-do cte src tail?)
  (##shape src src -3)
  (let* ((outer-cte cte)
         (code (##source-code src))
         (bindings-src (##sourcify (##cadr code) src))
         (exit-src (##sourcify (##caddr code) src))
         (exit (##source-code exit-src)))
    (##shape src exit-src -1)
    (let* ((bindings (##extract-bindings src bindings-src 'step #f))
           (vars (##map ##car bindings))
           (do-loop-vars (##list (macro-do-loop-var)))
           (inner-cte (##cte-frame-i cte do-loop-vars)))
      (macro-gen ##gen-let src
        do-loop-vars
        (##list
         (let ((cte inner-cte)
               (tail? #f))
           (macro-gen ##gen-prc-req-no-step src
             vars
             (let ((cte (##cte-frame-i cte (##cons (macro-self-var) vars)))
                   (tail? #t))
               (macro-gen ##gen-if3 src
                 (##comp-subexpr cte (##sourcify (##car exit) src) #f)
                 (##comp-seq cte src tail? #t (##cdr exit))
                 (let ((call
                        (let ((tail? (##tail-call? outer-cte tail?)))
                          (macro-gen ##gen-app-no-step src
                            (let ((tail? #f))
                              (macro-gen ##gen-loc-ref-no-step src ;; fetch do-loop-var
                                1
                                1))
                            (##comp-vals
                             cte
                             src
                             (##map (lambda (binding)
                                      (if (##pair? (##cddr binding))
                                          (##caddr binding)
                                          (##sourcify (##car binding) src)))
                                    bindings))))))
                   (if (##null? (##cdddr code))
                       call
                       (macro-gen ##gen-seq src
                         (##comp-seq cte src #f #t (##cdddr code))
                         call))))))))
        (let ((cte inner-cte)
              (tail? (##tail-call? outer-cte tail?)))
          (macro-gen ##gen-app-no-step src
            (let ((tail? #f))
              (macro-gen ##gen-loc-ref-no-step src ;; fetch do-loop-var
                0
                1))
            (##comp-vals cte src (##map ##cadr bindings))))
        #t))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-app cte src tail?)
  (let* ((code (##source-code src))
         (len (##proper-length code)))
    (if len
        (let ((tail? (##tail-call? cte tail?)))
          (macro-gen ##gen-app src
            (##comp-subexpr cte (##sourcify (##car code) src) #f)
            (##comp-vals cte src (##cdr code))))
        (##raise-expression-parsing-exception
         'ill-formed-call
         src))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-delay cte src tail?)
  (##shape src src 2)
  (let ((code (##source-code src)))
    (macro-gen ##gen-delay src
      (##comp-subexpr cte (##sourcify (##cadr code) src) #t))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-future cte src tail?)
  (##shape src src 2)
  (let ((code (##source-code src)))
    (macro-gen ##gen-future src
      (##comp-subexpr cte (##sourcify (##cadr code) src) #t))))

;;;============================================================================

;;; Code generation procedures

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


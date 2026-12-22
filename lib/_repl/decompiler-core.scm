;;; Decompilation of a piece of code

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(##define-macro (mk-degen params . def)
  `(let () (##declare (not inline)) (lambda ($code implicit-letrec* ,@params) ,@def)))

(##define-macro (degen proc . args)
  `(,proc $code implicit-letrec* ,@args))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##extract-container $code rte)
  (let loop ((c (macro-code-cte $code)) (r rte))
    (cond ((##cte-top? c)
           #f)
          ((##cte-frame? c)
           (let ((vars (##cte-frame-vars c)))
             (if (and (##pair? vars)
                      (let ((var (##car vars)))
                        (and (##var-i? var)
                             (##eq? (##var-i-name var) (macro-self-var)))))
                 (macro-rte-ref r 1)
                 (loop (##cte-parent-cte c) (macro-rte-up r)))))
          (else
           (loop (##cte-parent-cte c) r)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##begin? x) (and (##pair? x) (##eq? (##car x) 'begin)))
(define-prim (##cond? x)  (and (##pair? x) (##eq? (##car x) 'cond)))
(define-prim (##and? x)   (and (##pair? x) (##eq? (##car x) 'and)))
(define-prim (##or? x)    (and (##pair? x) (##eq? (##car x) 'or)))

(define-prim (##void-constant? x)
  (or (##eq? x (##void))
      (and (##pair? x)
           (##eq? (##car x) 'quote)
           (##pair? (##cdr x))
           (##eq? (##cadr x) (##void)))))

(define-prim (##lambda? x)
  (and (##pair? x)
       (##eq? (##car x) 'lambda)
       (##pair? (##cdr x))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim ##degen-top
  (mk-degen ()
    (##list (##decomp (^ 0)))))

(define-prim ##degen-cst
  (mk-degen ()
    (let ((val (^ 0)))
      (##list (##inverse-eval val)))))

(define-prim ##degen-loc-ref-x-y
  (mk-degen (up over)
    (##list (degen ##degen-up-over up over))))

(define-prim ##degen-up-over
  (mk-degen (up over)
    (let loop1 ((c (macro-code-cte $code)) (up up))
      (cond ((##cte-frame? c)
             (if (##fx= up 0)
                 (let loop2 ((vars (##cte-frame-vars c)) (i over))
                   (if (##fx< i 2)
                       (let ((var (##car vars)))
                         (if (##var-i? var)
                             (##var-i-name var)
                             (##var-c-name var)))
                       (loop2 (##cdr vars) (##fx- i 1))))
                 (loop1 (##cte-parent-cte c) (##fx- up 1))))
            (else
             (loop1 (##cte-parent-cte c) up))))))

(define-prim ##degen-loc-ref
  (mk-degen ()
    (degen ##degen-loc-ref-x-y (^ 0) (^ 1))))

(define-prim ##degen-glo-ref
  (mk-degen ()
    (##list (##global-var->identifier (^ 0)))))

(define-prim ##degen-loc-set
  (mk-degen ()
    (##list
     (##list 'set!
             (degen ##degen-up-over (^ 1) (^ 2))
             (##decomp (^ 0))))))

(define-prim ##degen-glo-set
  (mk-degen ()
    (##list
     (##list 'set!
             (##global-var->identifier (^ 1))
             (##decomp (^ 0))))))

(define-prim ##degen-glo-def
  (mk-degen ()
    (##list
     (##list 'define
             (##global-var->identifier (^ 1))
             (##decomp (^ 0))))))

(define-prim ##degen-if2
  (mk-degen ()
    (##list
     (##list 'if
             (##decomp (^ 0))
             (##decomp (^ 1))))))

(define-prim ##degen-if3
  (mk-degen ()
    (##list
     (##list 'if
             (##decomp (^ 0))
             (##decomp (^ 1))
             (##decomp (^ 2))))))

(define-prim ##degen-seq
  (mk-degen ()
    (let ((val1 (##decomp (^ 0)))
          (val2 (##decomp-body (^ 1) #f))) ;; #f means implicit begin
      (##cons val1
              val2))))

(define-prim ##degen-quasi-list->vector
  (mk-degen ()
    (##list
     (##list 'quasiquote
             (##list->vector
              (##degen-quasi-unquote-splicing-cdr
               (##decomp (^ 0))))))))

(define-prim ##degen-quasi-append
  (mk-degen ()
    (##list
     (##degen-quasi-append-aux
      (##degen-quasi-unquote-splicing (##decomp (^ 0)))
      (##decomp (^ 1))))))

(define-prim ##degen-quasi-cons
  (mk-degen ()
    (##list
     (##degen-quasi-append-aux
      (##degen-quasi-unquote (##decomp (^ 0)))
      (##decomp (^ 1))))))

(define-prim (##degen-quasi-append-aux a b)
  (##list 'quasiquote
          (##cons a
                  (##degen-quasi-unquote-splicing-cdr b))))

(define-prim (##degen-quasi-unquote expr)
  (let ((x (##degen-quasi-optimize expr)))
    (if x
        (##car x)
        (##list 'unquote expr))))

(define-prim (##degen-quasi-unquote-splicing-cdr expr)
  (let ((x (##degen-quasi-optimize expr)))
    (if x
        (##car x)
        (##list (##degen-quasi-unquote-splicing expr)))))

(define-prim (##degen-quasi-unquote-splicing expr)
  (##list 'unquote-splicing expr))

(define-prim (##degen-quasi-optimize expr)
  (let ((x (##degen-quasi-extract expr 'quasiquote)))
    (if x
        x
        (let ((y (##degen-quasi-extract expr 'quote)))
          (if (and y (##not (##pair? (##car y)))) ;; in case of embedded unquotes
              y
              #f)))))

(define-prim (##degen-quasi-extract expr tag)
  (and ;; #f ;; uncomment to disable optimization
   (##pair? expr)
   (##eq? (##car expr) tag)
   (let ((x (##cdr expr)))
     (and (##pair? x)
          (##null? (##cdr x))
          (##list (##car x))))))

(define-prim ##degen-cond-if
  (mk-degen ()
    (let ((val1 (##decomp (^ 0)))
          (val2 (##decomp-body (^ 1) #f)) ;; #f means implicit begin
          (val3 (##decomp (^ 2))))
      (##build-cond
       (##cons val1
               val2)
       val3))))

(define-prim ##degen-cond-or
  (mk-degen ()
    (let ((val1 (##decomp (^ 0)))
          (val2 (##decomp (^ 1))))
      (##build-cond (##list val1) val2))))

(define-prim ##degen-cond-send
  (mk-degen ()
    (let ((val1 (##decomp (^ 0)))
          (val2 (##decomp (^ 1)))
          (val3 (##decomp (^ 2))))
      (##build-cond (##list val1 '=> val2) val3))))

(define-prim (##build-cond clause rest)
  (##list
   (##cons 'cond
           (##cons clause
                   (cond ((##cond? rest)
                          (##cdr rest))
                         ((##void-constant? rest)
                          '())
                         (else
                          (##list (##cons 'else
                                          (##unbegin rest)))))))))

(define-prim ##degen-or
  (mk-degen ()
    (let ((val1 (##decomp (^ 0)))
          (val2 (##decomp (^ 1))))
      (##list
       (if (##or? val2)
           (##cons 'or (##cons val1 (##cdr val2)))
           (##list 'or val1 val2))))))

(define-prim ##degen-and
  (mk-degen ()
    (let ((val1 (##decomp (^ 0)))
          (val2 (##decomp (^ 1))))
      (##list
       (if (##and? val2)
           (##cons 'and (##cons val1 (##cdr val2)))
           (##list 'and val1 val2))))))

(define-prim ##degen-case
  (mk-degen ()
    (let ((val1 (##decomp (^ 0)))
          (val2 (##decomp (^ 1))))
      (##list
       (##cons 'case (##cons val1 val2))))))

(define-prim ##degen-case-list
  (mk-degen ()
    (let ((val1 (##decomp-body (^ 0) #f)) ;; #f means implicit begin
          (val2 (##decomp (^ 1))))
      (##list
       (##cons (##cons (^ 2)
                       val1)
               val2)))))

(define-prim ##degen-case-else
  (mk-degen ()
    (let ((val (##decomp (^ 0))))
      (##list
       (if (##void-constant? val)
           '()
           (##list (##cons 'else
                           (##unbegin val))))))))

(define-prim ##degen-case-send
  (mk-degen ()
    (let ((val1 (##decomp (^ 0)))
          (val2 (##decomp (^ 1))))
      (##list
       (##cons (##list (or (^ 2) 'else)
                       '=>
                       val1)
               val2)))))

(define-prim ##degen-let
  (mk-degen ()
    (let ((n
           (macro-code-length $code))
          (form
           (case (macro-code-ref $code (##fx- (macro-code-length $code) 1))
             ((#f) 'let)
             ((#t) 'letrec)
             (else 'letrec*))))
      (let loop1 ((i
                   (##fx- n 2))
                  (rev-frame-vars
                   (##reverse (##cte-frame-vars (macro-code-cte (^ 0)))))
                  (bindings
                   '()))

        (define (bind-single var val)
          (##cons (if (##eq? form 'letrec*)
                      (if (##lambda? val)
                          (##cons 'define
                                  (##cons (##cons var (##cadr val))
                                          (##cddr val)))
                          (##list 'define var val))
                      (##list var val))
                  bindings))

        (define (bind-multiple formals val)
          (##cons (##list 'define-values formals val)
                  bindings))

        (if (##fx< 0 i)
            (let* ((c (macro-code-ref $code i))
                   (val (##decomp c))
                   (cprc (macro-code-cprc c)))
              (if (and (##eq? form 'letrec*)
                       (##eq? cprc ##cprc-loc-def-vals))
                  (let* ((pattern
                          (let (($code c)) (^ 1)))
                         (nb-formals
                          (if (##fx< pattern 0)
                              (##fx- pattern)
                              pattern)))
                    (let loop2 ((j
                                 (if (##fx< pattern 0)
                                     (##fx- i 2)
                                     (##fx- i 1)))
                                (rev-frame-vars
                                 (if (##fx< pattern 0)
                                     (##cddr rev-frame-vars)
                                     (##cdr rev-frame-vars)))
                                (formals
                                 (if (##fx< pattern 0)
                                     (##cadr rev-frame-vars)
                                     '())))
                      (if (##fx<= (##fx- i j) nb-formals)
                          (loop2 (##fx- j 1)
                                 (##cdr rev-frame-vars)
                                 (##cons (##car rev-frame-vars)
                                         formals))
                          (loop1 j
                                 rev-frame-vars
                                 (bind-multiple formals val)))))
                  (loop1 (##fx- i 1)
                         (##cdr rev-frame-vars)
                         (bind-single (##car rev-frame-vars) val))))
            (let ((body
                   (##decomp-body (^ 0) #t))) ;; #t means implicit letrec*
              (if (##eq? form 'letrec*)
                  (let ((bindings-and-body
                         (##append bindings body)))
                    (if implicit-letrec*
                        bindings-and-body
                        (##list
                         (##cons 'let
                                 (##cons '()
                                         bindings-and-body)))))
                  (##list
                   (##cons form
                           (##cons bindings
                                   body))))))))))

(define-prim ##degen-let-values
  (mk-degen ()
    (let* ((n
            (macro-code-length $code))
           (bindings
            (##make-bindings-values
             (##cte-frame-vars (macro-code-cte (^ 0)))
             (macro-code-ref $code (##fx- n 2))
             $code))
           (form
            (case (macro-code-ref $code (##fx- (macro-code-length $code) 1))
              ((#f) 'let-values)
              ((#t) 'letrec-values)
              (else 'letrec*-values)))
           (body
            (##decomp-body (^ 0) #t))) ;; #t means implicit letrec*
      (##list
       (##cons form
               (##cons bindings
                       body))))))

(define-prim ##degen-loc-def-vals
  (mk-degen ()
    (##list (##decomp (^ 0)))))

(define-prim (##make-bindings-values vars patterns $code)
  (let ((vars-vect (##list->vector vars))) ;;TODO: do conversion to vectors elsewhere
    (let loop1 ((i (##fx- (##vector-length patterns) 1))
                (j (##fx- (##vector-length vars-vect) 1))
                (bindings '()))

      (define (build j n lst)
        (if (##fx< 0 n)
            (build (##fx- j 1)
                   (##fx- n 1)
                   (##cons (##vector-ref vars-vect j) lst))
            (loop1 (##fx- i 1)
                   j
                   (##cons (##list lst
                                   (##decomp (macro-code-ref $code i)))
                           bindings))))

      (if (##fx<= i 0)
          bindings
          (let ((pattern (##vector-ref patterns i)))
            (if (##fx< pattern 0)
                (build (##fx- j 1)
                       (##fx- -1 pattern)
                       (##vector-ref vars-vect j))
                (build j
                       pattern
                       '())))))))

(define-prim (##make-bindings l1 l2)
  (if (##pair? l1)
      (##cons (##list (##car l1) (##car l2))
              (##make-bindings (##cdr l1) (##cdr l2)))
      '()))

(define-prim ##degen-prc-req
  (mk-degen ()
    (let* ((n (macro-code-length $code))
           (body (##decomp-body (^ 0) #t)) ;; #t means implicit letrec*
           (params (macro-code-ref $code (##fx- n 1))))
      (##list
       (##cons 'lambda
               (##cons params
                       body))))))

(define-prim ##degen-prc-rest
  (mk-degen ()
    (let ((body (##decomp-body (^ 0) #t)) ;; #t means implicit letrec*
          (params (##make-params (^ 3) #t #f '())))
      (##list
       (##cons 'lambda
               (##cons params
                       body))))))

(define-prim ##degen-prc
  (mk-degen ()
    (let ((n (macro-code-length $code)))
      (let loop ((i (##fx- n 8)) (inits '()))
        (if (##not (##fx< i 1))
            (loop (##fx- i 1)
                  (##cons (##decomp (macro-code-ref $code i)) inits))
            (let ((body
                   (##decomp-body (^ 0) #t)) ;; #t means implicit letrec*
                  (params
                   (##make-params
                    (macro-code-ref $code (##fx- n 1))
                    (macro-code-ref $code (##fx- n 4))
                    (macro-code-ref $code (##fx- n 3))
                    inits)))
              (##list
               (##cons 'lambda
                       (##cons params
                               body)))))))))

(define-prim (##make-params parms rest? keys inits)
  (let* ((nb-parms
          (##length parms))
         (nb-inits
          (##length inits))
         (nb-reqs
          (##fx- nb-parms (##fx+ nb-inits (if rest? 1 0))))
         (nb-opts
          (##fx- nb-inits (if keys (##vector-length keys) 0))))

    (define (build-reqs)
      (let loop ((parms parms)
                 (i nb-reqs))
        (if (##fx= i 0)
            (build-opts parms)
            (let ((parm (##car parms)))
              (##cons parm
                      (loop (##cdr parms)
                            (##fx- i 1)))))))

    (define (build-opts parms)
      (if (##fx= nb-opts 0)
          (build-rest-and-keys parms inits)
          (##cons #!optional
                  (let loop ((parms parms)
                             (i nb-opts)
                             (inits inits))
                    (if (##fx= i 0)
                        (build-rest-and-keys parms inits)
                        (let ((parm (##car parms))
                              (init (##car inits)))
                          (##cons (if (##eq? init #f) parm (##list parm init))
                                  (loop (##cdr parms)
                                        (##fx- i 1)
                                        (##cdr inits)))))))))

    (define (build-rest-and-keys parms inits)
      (if (##eq? rest? 'dsssl)
          (##cons #!rest
                  (##cons (##car parms)
                          (build-keys (##cdr parms) inits)))
          (build-keys parms inits)))

    (define (build-keys parms inits)
      (if (##not keys)
          (build-rest-at-end parms)
          (##cons #!key
                  (let loop ((parms parms)
                             (i (##vector-length keys))
                             (inits inits))
                    (if (##fx= i 0)
                        (build-rest-at-end parms)
                        (let ((parm (##car parms))
                              (init (##car inits)))
                          (##cons (if (##eq? init #f) parm (##list parm init))
                                  (loop (##cdr parms)
                                        (##fx- i 1)
                                        (##cdr inits)))))))))

    (define use-dotted-rest-parameter-when-possible? #t)

    (define (build-rest-at-end parms)
      (if (##eq? rest? #t)
          (if use-dotted-rest-parameter-when-possible?
              (##car parms)
              (##cons #!rest (##cons (##car parms) '())))
          '()))

    (build-reqs)))

(define-prim ##degen-app0
  (mk-degen ()
    (##list
     (##list (##decomp (^ 0))))))

(define-prim ##degen-app1
  (mk-degen ()
    (##list
     (##list (##decomp (^ 0))
             (##decomp (^ 1))))))

(define-prim ##degen-app2
  (mk-degen ()
    (##list
     (##list (##decomp (^ 0))
             (##decomp (^ 1))
             (##decomp (^ 2))))))

(define-prim ##degen-app3
  (mk-degen ()
    (##list
     (##list (##decomp (^ 0))
             (##decomp (^ 1))
             (##decomp (^ 2))
             (##decomp (^ 3))))))

(define-prim ##degen-app4
  (mk-degen ()
    (##list
     (##list (##decomp (^ 0))
             (##decomp (^ 1))
             (##decomp (^ 2))
             (##decomp (^ 3))
             (##decomp (^ 4))))))

(define-prim ##degen-app
  (mk-degen ()
    (let ((n (macro-code-length $code)))
      (let loop ((i (##fx- n 1)) (vals '()))
        (if (##not (##fx< i 0))
            (loop (##fx- i 1)
                  (##cons (##decomp (macro-code-ref $code i)) vals))
            (##list vals))))))

(define-prim ##degen-delay
  (mk-degen ()
    (##list
     (##list 'delay (##decomp (^ 0))))))

(define-prim ##degen-future
  (mk-degen ()
    (##list
     (##list 'future (##decomp (^ 0))))))

(define-prim ##degen-reraise
  (mk-degen ()
    (##list
     (##void))))

(define ##degen-guard
  (mk-degen (form)
    (let ((body (##decomp-body (^ 0) #f)) ;; #f means implicit begin
          (handler (##decomp (^ 1))))
      (##list
       (##cons form
               (##cons (##cons
                        (##car (##cte-frame-vars (macro-code-cte (^ 1))))
                        (if (##pair? handler) ;; cond form?
                            (##cdr handler)
                            '()))
                       body))))))


    (define case-fx=
      (gen-simple-case-fixnum **fx=-sym))

    (define case-fx<
      (gen-simple-case-fixnum **fx<-sym))

    (define case-fx>
      (gen-simple-case-fixnum **fx>-sym))

    (define case-fx<=
      (gen-simple-case-fixnum **fx<=-sym))

    (define case-fx>=
      (gen-simple-case-fixnum **fx>=-sym))

    (define case-fxzero?
      (gen-simple-case-fixnum **fxzero?-sym))

    (define case-fxpositive?
      (gen-simple-case-fixnum **fxpositive?-sym))

    (define case-fxnegative?
      (gen-simple-case-fixnum **fxnegative?-sym))

    (define case-fxodd?
      (gen-simple-case-fixnum **fxodd?-sym))

    (define case-fxeven?
      (gen-simple-case-fixnum **fxeven?-sym))

    (define case-fxmax
      (gen-fixnum-case
       (make-nary-generator
        gen-fixnum-0 ; ignored
        gen-first-arg
        (make-fold-generator **fxmax-sym))))

    (define case-fxmin
      (gen-fixnum-case
       (make-nary-generator
        gen-fixnum-0 ; ignored
        gen-first-arg
        (make-fold-generator **fxmin-sym))))

    (define case-fxwrap+
      (gen-fixnum-case
       (make-nary-generator
        gen-fixnum-0
        gen-first-arg
        (make-fold-generator **fxwrap+-sym))))

    (define case-fx+
      (gen-fixnum-case
       (make-nary-generator
        gen-fixnum-0
        gen-first-arg
        (make-conditional-fold-generator **fx+?-sym))))

    (define case-fxwrap*
      (gen-fixnum-case
       (make-nary-generator
        gen-fixnum-1
        gen-first-arg
        (make-fold-generator **fxwrap*-sym))))

    (define case-fx*
      (gen-fixnum-case
       (make-nary-generator
        gen-fixnum-1
        gen-first-arg
        (make-conditional-fold-generator **fx*?-sym))))

    (define case-fxwrap-
      (gen-fixnum-case
       (make-nary-generator
        gen-fixnum-0 ; ignored
        (make-prim-generator **fxwrap--sym)
        (make-fold-generator **fxwrap--sym))))

    (define case-fx-
      (gen-fixnum-case
       (make-nary-generator
        gen-fixnum-0 ; ignored
        (make-conditional-fixed-arity-generator **fx-?-sym)
        (lambda (source env vars out-of-line)
          (gen-conditional-fold source env
            vars
            out-of-line
            (lambda (source env var1 var2)
              (gen-call-prim-vars-notsafe source env
                **fx-?-sym
                (list var1 var2))))))))

    (define case-fxwrapquotient
      (gen-fixnum-division-case
       (lambda (source env vars out-of-line)
         (gen-call-prim-vars-notsafe source env
           **fxwrapquotient-sym
           vars))))

    (define case-fxquotient
      (gen-fixnum-division-case
       (lambda (source env vars out-of-line)
         (new-tst source env
           (gen-call-prim-notsafe source env
             **eqv?-sym
             (list (new-ref source env
                     (cadr vars))
                   (new-cst source env
                     -1)))
           (new-disj source env
             (gen-call-prim-vars-notsafe source env
               **fx-?-sym
               (list (car vars)))
             (out-of-line))
           (gen-call-prim-vars-notsafe source env
             **fxquotient-sym
             vars)))))

    (define case-fixnum/
      (gen-fixnum-case
       (make-nary-generator
        gen-fixnum-0 ; ignored
        (lambda (source env vars out-of-line)
          ;; call / to compute inverse
          (out-of-line))
        (lambda (source env vars out-of-line)
          (new-tst source env
            (gen-disj-multi source env
              (map (lambda (var)
                     (gen-call-prim-notsafe source env
                       **fx<=-sym
                       (list (new-cst source env
                               -1)
                             (new-ref source env
                               var)
                             (new-cst source env
                               0))))
                   (reverse (cdr vars))))
            (out-of-line)
            (let ()

              (define (fold-quotient accu-var rest-vars)
                (if (null? rest-vars)
                    (new-ref source env
                      accu-var)
                    (let* ((rest-var1 (car rest-vars))
                           (q-var (new-temp-variable source 'quotient))
                           (r-var (new-temp-variable source 'remainder)))
                      (new-call source env
                        (new-prc source env
                          #f
                          #f
                          (list q-var r-var)
                          '()
                          #f
                          #f
                          (new-tst source env
                            (gen-call-prim-notsafe source env
                              **fx=-sym
                              (list (new-ref source env
                                      r-var)
                                    (new-cst source env
                                      0)))
                            (fold-quotient q-var (cdr rest-vars))
                            (out-of-line)))
                        (list (gen-call-prim-notsafe source env
                                **fxquotient-sym
                                (list (new-ref source env
                                        accu-var)
                                      (new-ref source env
                                        rest-var1)))
                              (gen-call-prim-notsafe source env
                                **fxremainder-sym
                                (list (new-ref source env
                                        accu-var)
                                      (new-ref source env
                                        rest-var1))))))))

              (fold-quotient (car vars) (cdr vars))))))))

    (define case-fxremainder
      (gen-fixnum-division-case
       (make-prim-generator **fxremainder-sym)))

    (define case-fxmodulo
      (gen-fixnum-division-case
       (make-prim-generator **fxmodulo-sym)))

    (define case-fxwrapabs
      (gen-simple-case-fixnum **fxwrapabs-sym))

    (define case-fxabs
      (gen-fixnum-case
       (make-conditional-fixed-arity-generator **fxabs?-sym)))

    (define case-fxwrapsquare
      (gen-simple-case-fixnum **fxwrapsquare-sym))

    (define case-fxsquare
      (gen-fixnum-case
       (make-conditional-fixed-arity-generator **fxsquare?-sym)))

    (define case-fxand
      (gen-simple-case-fixnum **fxand-sym))

    (define case-fxandc1
      (gen-simple-case-fixnum **fxandc1-sym))

    (define case-fxandc2
      (gen-simple-case-fixnum **fxandc2-sym))

    (define case-fxeqv
      (gen-simple-case-fixnum **fxeqv-sym))

    (define case-fxior
      (gen-simple-case-fixnum **fxior-sym))

    (define case-fxnand
      (gen-simple-case-fixnum **fxnand-sym))

    (define case-fxnor
      (gen-simple-case-fixnum **fxnor-sym))

    (define case-fxnot
      (gen-simple-case-fixnum **fxnot-sym))

    (define case-fxorc1
      (gen-simple-case-fixnum **fxorc1-sym))

    (define case-fxorc2
      (gen-simple-case-fixnum **fxorc2-sym))

    (define case-fxxor
      (gen-simple-case-fixnum **fxxor-sym))

    (define case-fxwraparithmetic-shift
      (gen-fixnum-case
       (make-conditional-fixed-arity-generator
        **fxwraparithmetic-shift?-sym)))

    (define case-fxarithmetic-shift
      (gen-fixnum-case
       (make-conditional-fixed-arity-generator
        **fxarithmetic-shift?-sym)))

    (define case-fxwraparithmetic-shift-left
      (gen-fixnum-case
       (make-conditional-fixed-arity-generator
        **fxwraparithmetic-shift-left?-sym)))

    (define case-fxarithmetic-shift-left
      (gen-fixnum-case
       (make-conditional-fixed-arity-generator
        **fxarithmetic-shift-left?-sym)))

    (define case-fxarithmetic-shift-right
      (gen-fixnum-case
       (make-conditional-fixed-arity-generator
        **fxarithmetic-shift-right?-sym)))

    (define case-fxwraplogical-shift-right
      (gen-fixnum-case
       (make-conditional-fixed-arity-generator
        **fxwraplogical-shift-right?-sym)))

    (define case-fixnum->flonum
      (gen-fixnum-case
       (make-prim-generator **fixnum->flonum-sym)))

    (define case-fixnum-exact->inexact
      (gen-fixnum-case
       (make-prim-generator **fixnum->flonum-sym)))

    (define case-fixnum-inexact->exact
      (gen-fixnum-case
       gen-first-arg))

    (define case-fl=
      (gen-simple-case-flonum **fl=-sym))

    (define case-ifl=
      (gen-simple-case-iflonum **ifl=-sym))

    (define case-fl<
      (gen-simple-case-flonum **fl<-sym))

    (define case-ifl<
      (gen-simple-case-iflonum **ifl<-sym))

    (define case-fl>
      (gen-simple-case-flonum **fl>-sym))

    (define case-ifl>
      (gen-simple-case-iflonum **ifl>-sym))

    (define case-fl<=
      (gen-simple-case-flonum **fl<=-sym))

    (define case-ifl<=
      (gen-simple-case-iflonum **ifl<=-sym))

    (define case-fl>=
      (gen-simple-case-flonum **fl>=-sym))

    (define case-ifl>=
      (gen-simple-case-iflonum **ifl>=-sym))

    (define case-flinteger?
      (gen-simple-case-flonum **flinteger?-sym))

    (define case-iflinteger?
      (gen-simple-case-iflonum **iflinteger?-sym))

    (define case-flzero?
      (gen-simple-case-flonum **flzero?-sym))

    (define case-iflzero?
      (gen-simple-case-iflonum **iflzero?-sym))

    (define case-flpositive?
      (gen-simple-case-flonum **flpositive?-sym))

    (define case-iflpositive?
      (gen-simple-case-iflonum **iflpositive?-sym))

    (define case-flnegative?
      (gen-simple-case-flonum **flnegative?-sym))

    (define case-iflnegative?
      (gen-simple-case-iflonum **iflnegative?-sym))

    (define case-flodd?
      (gen-odd-even-flonum-case
       (list **flonum?-sym)
       (make-prim-generator **flodd?-sym)))

    (define case-iflodd?
      (gen-odd-even-flonum-case
       (list **iflonum?-sym)
       (make-prim-generator **iflodd?-sym)))

    (define case-fleven?
      (gen-odd-even-flonum-case
       (list **flonum?-sym)
       (make-prim-generator **fleven?-sym)))

    (define case-ifleven?
      (gen-odd-even-flonum-case
       (list **iflonum?-sym)
       (make-prim-generator **ifleven?-sym)))

    (define case-flfinite?
      (gen-simple-case-flonum **flfinite?-sym))

    (define case-iflfinite?
      (gen-simple-case-iflonum **iflfinite?-sym))

    (define case-flinfinite?
      (gen-simple-case-flonum **flinfinite?-sym))

    (define case-iflinfinite?
      (gen-simple-case-iflonum **iflinfinite?-sym))

    (define case-flnan?
      (gen-simple-case-flonum **flnan?-sym))

    (define case-iflnan?
      (gen-simple-case-iflonum **iflnan?-sym))

    (define case-flmax
      (gen-flonum-case
       (make-nary-generator
        gen-flonum-0 ; ignored
        gen-first-arg
        (make-fold-generator **flmax-sym))))

    (define case-iflmax
      (gen-iflonum-case
       (make-nary-generator
        gen-flonum-0 ; ignored
        gen-first-arg
        (make-fold-generator **iflmax-sym))))

    (define case-flmin
      (gen-flonum-case
       (make-nary-generator
        gen-flonum-0 ; ignored
        gen-first-arg
        (make-fold-generator **flmin-sym))))

    (define case-iflmin
      (gen-iflonum-case
       (make-nary-generator
        gen-flonum-0 ; ignored
        gen-first-arg
        (make-fold-generator **iflmin-sym))))

    (define case-fl+
      (gen-flonum-case
       (make-nary-generator
        gen-flonum-0
        gen-first-arg
        (make-fold-generator **fl+-sym))))

    (define case-ifl+
      (gen-iflonum-case
       (make-nary-generator
        gen-flonum-0
        gen-first-arg
        (make-fold-generator **ifl+-sym))))

    (define case-fl*
      (gen-flonum-case
       (make-nary-generator
        gen-flonum-1
        gen-first-arg
        (make-fold-generator **fl*-sym))))

    (define case-ifl*
      (gen-iflonum-case
       (make-nary-generator
        gen-flonum-1
        gen-first-arg
        (make-fold-generator **ifl*-sym))))

    (define case-fl-
      (gen-flonum-case
       (make-nary-generator
        gen-flonum-0 ; ignored
        (make-prim-generator **fl--sym)
        (make-fold-generator **fl--sym))))

    (define case-ifl-
      (gen-iflonum-case
       (make-nary-generator
        gen-flonum-0 ; ignored
        (make-prim-generator **ifl--sym)
        (make-fold-generator **ifl--sym))))

    (define case-fl/
      (gen-flonum-case
       (make-nary-generator
        gen-flonum-0 ; ignored
        (make-prim-generator **fl/-sym)
        (make-fold-generator **fl/-sym))))

    (define case-ifl/
      (gen-iflonum-case
       (make-nary-generator
        gen-flonum-0 ; ignored
        (make-prim-generator **ifl/-sym)
        (make-fold-generator **ifl/-sym))))

    (define case-flabs
      (gen-simple-case-flonum **flabs-sym))

    (define case-iflabs
      (gen-simple-case-iflonum **iflabs-sym))

    (define case-flsquare
      (gen-simple-case-flonum **flsquare-sym))

    (define case-iflsquare
      (gen-simple-case-iflonum **iflsquare-sym))

    (define case-flfloor
      (gen-finite-flonum-case
       (make-prim-generator **flfloor-sym)
       'flonum))

    (define case-iflfloor
      (gen-finite-flonum-case
       (make-prim-generator **iflfloor-sym)
       'iflonum))

    (define case-flceiling
      (gen-finite-flonum-case
       (make-prim-generator **flceiling-sym)
       'flonum))

    (define case-iflceiling
      (gen-finite-flonum-case
       (make-prim-generator **iflceiling-sym)
       'iflonum))

    (define case-fltruncate
      (gen-finite-flonum-case
       (make-prim-generator **fltruncate-sym)
       'flonum))

    (define case-ifltruncate
      (gen-finite-flonum-case
       (make-prim-generator **ifltruncate-sym)
       'iflonum))

    (define case-flround
      (gen-finite-flonum-case
       (make-prim-generator **flround-sym)
       'flonum))

    (define case-iflround
      (gen-finite-flonum-case
       (make-prim-generator **iflround-sym)
       'iflonum))

    (define case-flexp
      (gen-simple-case-flonum **flexp-sym))

    (define case-iflexp
      (gen-simple-case-iflonum **iflexp-sym))

    (define case-fllog
      (gen-simple-case-flonum **fllog-sym))

    (define case-ifllog
      (gen-simple-case-iflonum **ifllog-sym))

    (define case-log-flonum
      (gen-log-flonum-case
       (make-prim-generator **fllog-sym)
       'flonum))

    (define case-log-iflonum
      (gen-log-flonum-case
       (make-prim-generator **ifllog-sym)
       'iflonum))

    (define case-flsin
      (gen-simple-case-flonum **flsin-sym))

    (define case-iflsin
      (gen-simple-case-iflonum **iflsin-sym))

    (define case-flcos
      (gen-simple-case-flonum **flcos-sym))

    (define case-iflcos
      (gen-simple-case-iflonum **iflcos-sym))

    (define case-fltan
      (gen-simple-case-flonum **fltan-sym))

    (define case-ifltan
      (gen-simple-case-iflonum **ifltan-sym))

    (define case-flasin
      (gen-simple-case-flonum **flasin-sym))

    (define case-iflasin
      (gen-simple-case-iflonum **iflasin-sym))

    (define case-asin-flonum
      (gen-asin-acos-atanh-flonum-case
       (make-prim-generator **flasin-sym)
       'flonum))

    (define case-asin-iflonum
      (gen-asin-acos-atanh-flonum-case
       (make-prim-generator **flasin-sym)
       'iflonum))

    (define case-flacos
      (gen-simple-case-flonum **flacos-sym))

    (define case-acos-flonum
      (gen-asin-acos-atanh-flonum-case
       (make-prim-generator **flacos-sym)
       'flonum))

    (define case-acos-iflonum
      (gen-asin-acos-atanh-flonum-case
       (make-prim-generator **iflacos-sym)
       'iflonum))

    (define case-flatan
      (gen-simple-case-flonum **flatan-sym))

    (define case-iflatan
      (gen-simple-case-iflonum **iflatan-sym))

    (define case-flsinh
      (gen-simple-case-flonum **flsinh-sym))

    (define case-iflsinh
      (gen-simple-case-iflonum **iflsinh-sym))

    (define case-flcosh
      (gen-simple-case-flonum **flcosh-sym))

    (define case-iflcosh
      (gen-simple-case-iflonum **iflcosh-sym))

    (define case-fltanh
      (gen-simple-case-flonum **fltanh-sym))

    (define case-ifltanh
      (gen-simple-case-iflonum **ifltanh-sym))

    (define case-flasinh
      (gen-simple-case-flonum **flasinh-sym))

    (define case-iflasinh
      (gen-simple-case-iflonum **iflasinh-sym))

    (define case-flacosh
      (gen-simple-case-flonum **flacosh-sym))

    (define case-iflacosh
      (gen-simple-case-iflonum **iflacosh-sym))

    (define case-acosh-flonum
      (gen-acosh-flonum-case
       (make-prim-generator **flacosh-sym)
       'flonum))

    (define case-acosh-iflonum
      (gen-acosh-flonum-case
       (make-prim-generator **iflacosh-sym)
       'iflonum))

    (define case-flatanh
      (gen-simple-case-flonum **flatanh-sym))

    (define case-iflatanh
      (gen-simple-case-iflonum **iflatanh-sym))

    (define case-atanh-flonum
      (gen-asin-acos-atanh-flonum-case
       (make-prim-generator **flatanh-sym)
       'flonum))

    (define case-atanh-iflonum
      (gen-asin-acos-atanh-flonum-case
       (make-prim-generator **iflatanh-sym)
       'iflonum))

    (define case-flhypot
      (gen-simple-case-flonum **flhypot-sym))

    (define case-iflhypot
      (gen-simple-case-iflonum **iflhypot-sym))

    (define case-flexpt
      (gen-simple-case-flonum **flexpt-sym))

    (define case-iflexpt
      (gen-simple-case-iflonum **iflexpt-sym))

    (define case-expt-flonum
      (gen-expt-flonum-case
       (make-prim-generator **flexpt-sym)
       'flonum))

    (define case-expt-iflonum
      (gen-expt-flonum-case
       (make-prim-generator **iflexpt-sym)
       'iflonum))

    (define case-flsqrt
      (gen-simple-case-flonum **flsqrt-sym))

    (define case-iflsqrt
      (gen-simple-case-iflonum **iflsqrt-sym))

    (define case-sqrt-flonum
      (gen-sqrt-flonum-case
       (make-prim-generator **flsqrt-sym)
       'flonum))

    (define case-sqrt-iflonum
      (gen-sqrt-flonum-case
       (make-prim-generator **iflsqrt-sym)
       'iflonum))

    (define case-flonum-exact->inexact
      (gen-flonum-case
       gen-first-arg))

    (define case-iflonum-exact->inexact
      (gen-iflonum-case
       gen-first-arg))

    (define case-flonum-inexact->exact
      no-case)

    (define case-iflonum-inexact->exact
      no-case)

    (define (case-eqv?-or-equal? prim)
      (lambda (source
               env
               vars
               check-run-time-binding
               out-of-line
               fail)
        (gen-check-run-time-binding
         check-run-time-binding
         source
         env
         (lambda ()
           (let ((var1 (car vars))
                 (var2 (cadr vars)))
             (new-disj source env
               (gen-call-prim-notsafe source env
                 **eq?-sym
                 (list (new-ref source env
                         var1)
                       (new-ref source env
                         var2)))
               (new-conj source env
                 (gen-call-prim-notsafe source env
                   prim
                   (list (new-ref source env
                           var1)
                         (new-ref source env
                           var2)))
                 (out-of-line)))))
         fail)))

    (define case-real?
      (lambda (source
               env
               vars
               check-run-time-binding
               out-of-line
               fail)
        (gen-check-run-time-binding
         check-run-time-binding
         source
         env
         (lambda ()
           (new-disj source env
             (gen-call-prim-vars-notsafe source env **fixnum?-sym vars)
             (new-disj source env
               (gen-call-prim-vars-notsafe source env **flonum?-sym vars)
               (gen-call-prim-vars-notsafe source env **real?-sym vars))))
         fail)))

    (define case-rational?
      (lambda (source
               env
               vars
               check-run-time-binding
               out-of-line
               fail)
        (gen-check-run-time-binding
         check-run-time-binding
         source
         env
         (lambda ()
           (new-disj source env
             (gen-call-prim-vars-notsafe source env **fixnum?-sym vars)
             (new-tst source env
               (gen-call-prim-vars-notsafe source env **flonum?-sym vars)
               (gen-call-prim-vars-notsafe source env **flfinite?-sym vars)
               (gen-call-prim-vars-notsafe source env **rational?-sym vars))))
         fail)))

    (define case-integer?
      (lambda (source
               env
               vars
               check-run-time-binding
               out-of-line
               fail)
        (gen-check-run-time-binding
         check-run-time-binding
         source
         env
         (lambda ()
           (new-disj source env
             (gen-call-prim-vars-notsafe source env **fixnum?-sym vars)
             (gen-call-prim-vars-notsafe source env **integer?-sym vars)))
         fail)))

    (define (case-exact? fallback)
      (lambda (source
               env
               vars
               check-run-time-binding
               out-of-line
               fail)
        (gen-check-run-time-binding
         check-run-time-binding
         source
         env
         (lambda ()
           (new-disj source env
             (gen-call-prim-vars-notsafe source env **fixnum?-sym vars)
             (new-conj source env
               (gen-call-prim-notsafe source env
                 **not-sym
                 (list (gen-call-prim-vars-notsafe source env **flonum?-sym vars)))
               (gen-call-prim-vars source env fallback vars))))
         fail)))

    (define (case-inexact? fallback)
      (lambda (source
               env
               vars
               check-run-time-binding
               out-of-line
               fail)
        (gen-check-run-time-binding
         check-run-time-binding
         source
         env
         (lambda ()
           (new-conj source env
             (gen-call-prim-notsafe source env
               **not-sym
               (list (gen-call-prim-vars-notsafe source env **fixnum?-sym vars)))
             (new-disj source env
               (gen-call-prim-vars-notsafe source env **flonum?-sym vars)
               (gen-call-prim-vars source env fallback vars))))
         fail)))


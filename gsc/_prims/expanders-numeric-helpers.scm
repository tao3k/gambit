  (define **real?-sym     (string->canonical-symbol "##real?"))
  (define **rational?-sym (string->canonical-symbol "##rational?"))
  (define **integer?-sym  (string->canonical-symbol "##integer?"))
  (define **exact?-sym    (string->canonical-symbol "##exact?"))
  (define **inexact?-sym  (string->canonical-symbol "##inexact?"))
  (define exact?-sym      (string->canonical-symbol "exact?"))
  (define inexact?-sym    (string->canonical-symbol "inexact?"))

  (define **fx=-sym (string->canonical-symbol "##fx="))
  (define **fx<-sym (string->canonical-symbol "##fx<"))
  (define **fx>-sym (string->canonical-symbol "##fx>"))
  (define **fx<=-sym (string->canonical-symbol "##fx<="))
  (define **fx>=-sym (string->canonical-symbol "##fx>="))

  (define **fxzero?-sym (string->canonical-symbol "##fxzero?"))
  (define **fxpositive?-sym (string->canonical-symbol "##fxpositive?"))
  (define **fxnegative?-sym (string->canonical-symbol "##fxnegative?"))

  (define **fxodd?-sym (string->canonical-symbol "##fxodd?"))
  (define **fxeven?-sym (string->canonical-symbol "##fxeven?"))

  (define **fxmax-sym (string->canonical-symbol "##fxmax"))
  (define **fxmin-sym (string->canonical-symbol "##fxmin"))

  (define **fxwrap+-sym (string->canonical-symbol "##fxwrap+"))
  (define **fx+-sym (string->canonical-symbol "##fx+"))
  (define **fx+?-sym (string->canonical-symbol "##fx+?"))
  (define **fxwrap*-sym (string->canonical-symbol "##fxwrap*"))
  (define **fx*-sym (string->canonical-symbol "##fx*"))
  (define **fx*?-sym (string->canonical-symbol "##fx*?"))
  (define **fxwrap--sym (string->canonical-symbol "##fxwrap-"))
  (define **fx--sym (string->canonical-symbol "##fx-"))
  (define **fx-?-sym (string->canonical-symbol "##fx-?"))
  (define **fxwrapquotient-sym (string->canonical-symbol "##fxwrapquotient"))
  (define **fxquotient-sym (string->canonical-symbol "##fxquotient"))
  (define **fxremainder-sym (string->canonical-symbol "##fxremainder"))
  (define **fxmodulo-sym (string->canonical-symbol "##fxmodulo"))

  (define **fxwrapabs-sym (string->canonical-symbol "##fxwrapabs"))
  (define **fxabs-sym (string->canonical-symbol "##fxabs"))
  (define **fxabs?-sym (string->canonical-symbol "##fxabs?"))

  (define **fxwrapsquare-sym (string->canonical-symbol "##fxwrapsquare"))
  (define **fxsquare-sym (string->canonical-symbol "##fxsquare"))
  (define **fxsquare?-sym (string->canonical-symbol "##fxsquare?"))

  (define **fxand-sym   (string->canonical-symbol "##fxand"))
  (define **fxandc1-sym (string->canonical-symbol "##fxandc1"))
  (define **fxandc2-sym (string->canonical-symbol "##fxandc2"))
  (define **fxeqv-sym   (string->canonical-symbol "##fxeqv"))
  (define **fxior-sym   (string->canonical-symbol "##fxior"))
  (define **fxnand-sym  (string->canonical-symbol "##fxnand"))
  (define **fxnor-sym   (string->canonical-symbol "##fxnor"))
  (define **fxnot-sym   (string->canonical-symbol "##fxnot"))
  (define **fxorc1-sym  (string->canonical-symbol "##fxorc1"))
  (define **fxorc2-sym  (string->canonical-symbol "##fxorc2"))
  (define **fxxor-sym   (string->canonical-symbol "##fxxor"))

  (define bitwise-and-sym   (string->canonical-symbol "bitwise-and"))
  (define bitwise-andc1-sym (string->canonical-symbol "bitwise-andc1"))
  (define bitwise-andc2-sym (string->canonical-symbol "bitwise-andc2"))
  (define bitwise-eqv-sym   (string->canonical-symbol "bitwise-eqv"))
  (define bitwise-ior-sym   (string->canonical-symbol "bitwise-ior"))
  (define bitwise-nand-sym  (string->canonical-symbol "bitwise-nand"))
  (define bitwise-nor-sym   (string->canonical-symbol "bitwise-nor"))
  (define bitwise-not-sym   (string->canonical-symbol "bitwise-not"))
  (define bitwise-orc1-sym  (string->canonical-symbol "bitwise-orc1"))
  (define bitwise-orc2-sym  (string->canonical-symbol "bitwise-orc2"))
  (define bitwise-xor-sym   (string->canonical-symbol "bitwise-xor"))

  (define **fxwraparithmetic-shift-sym
    (string->canonical-symbol "##fxwraparithmetic-shift"))
  (define **fxwraparithmetic-shift?-sym
    (string->canonical-symbol "##fxwraparithmetic-shift?"))
  (define **fxarithmetic-shift?-sym
    (string->canonical-symbol "##fxarithmetic-shift?"))
  (define **fxwraparithmetic-shift-left-sym
    (string->canonical-symbol "##fxwraparithmetic-shift-left"))
  (define **fxwraparithmetic-shift-left?-sym
    (string->canonical-symbol "##fxwraparithmetic-shift-left?"))
  (define **fxarithmetic-shift-left?-sym
    (string->canonical-symbol "##fxarithmetic-shift-left?"))
  (define **fxarithmetic-shift-right?-sym
    (string->canonical-symbol "##fxarithmetic-shift-right?"))
  (define **fxwraplogical-shift-right?-sym
    (string->canonical-symbol "##fxwraplogical-shift-right?"))

  (define **flonum?-sym (string->canonical-symbol "##flonum?"))
  (define **iflonum?-sym (string->canonical-symbol "##iflonum?"))

  (define **fl=-sym (string->canonical-symbol "##fl="))
  (define **ifl=-sym (string->canonical-symbol "##ifl="))
  (define **fl<-sym (string->canonical-symbol "##fl<"))
  (define **ifl<-sym (string->canonical-symbol "##ifl<"))
  (define **fl>-sym (string->canonical-symbol "##fl>"))
  (define **ifl>-sym (string->canonical-symbol "##ifl>"))
  (define **fl<=-sym (string->canonical-symbol "##fl<="))
  (define **ifl<=-sym (string->canonical-symbol "##ifl<="))
  (define **fl>=-sym (string->canonical-symbol "##fl>="))
  (define **ifl>=-sym (string->canonical-symbol "##ifl>="))

  (define **flinteger?-sym (string->canonical-symbol "##flinteger?"))
  (define **iflinteger?-sym (string->canonical-symbol "##iflinteger?"))
  (define **flzero?-sym (string->canonical-symbol "##flzero?"))
  (define **iflzero?-sym (string->canonical-symbol "##iflzero?"))
  (define **flpositive?-sym (string->canonical-symbol "##flpositive?"))
  (define **iflpositive?-sym (string->canonical-symbol "##iflpositive?"))
  (define **flnegative?-sym (string->canonical-symbol "##flnegative?"))
  (define **iflnegative?-sym (string->canonical-symbol "##iflnegative?"))
  (define **flodd?-sym (string->canonical-symbol "##flodd?"))
  (define **iflodd?-sym (string->canonical-symbol "##iflodd?"))
  (define **fleven?-sym (string->canonical-symbol "##fleven?"))
  (define **ifleven?-sym (string->canonical-symbol "##ifleven?"))
  (define **flfinite?-sym (string->canonical-symbol "##flfinite?"))
  (define **iflfinite?-sym (string->canonical-symbol "##iflfinite?"))
  (define **flinfinite?-sym (string->canonical-symbol "##flinfinite?"))
  (define **iflinfinite?-sym (string->canonical-symbol "##iflinfinite?"))
  (define **flnan?-sym (string->canonical-symbol "##flnan?"))
  (define **iflnan?-sym (string->canonical-symbol "##iflnan?"))
  (define **flmax-sym (string->canonical-symbol "##flmax"))
  (define **iflmax-sym (string->canonical-symbol "##iflmax"))
  (define **flmin-sym (string->canonical-symbol "##flmin"))
  (define **iflmin-sym (string->canonical-symbol "##iflmin"))
  (define **fl+-sym (string->canonical-symbol "##fl+"))
  (define **ifl+-sym (string->canonical-symbol "##ifl+"))
  (define **fl*-sym (string->canonical-symbol "##fl*"))
  (define **ifl*-sym (string->canonical-symbol "##ifl*"))
  (define **fl--sym (string->canonical-symbol "##fl-"))
  (define **ifl--sym (string->canonical-symbol "##ifl-"))
  (define **fl/-sym (string->canonical-symbol "##fl/"))
  (define **ifl/-sym (string->canonical-symbol "##ifl/"))
  (define **flabs-sym (string->canonical-symbol "##flabs"))
  (define **iflabs-sym (string->canonical-symbol "##iflabs"))
  (define **flsquare-sym (string->canonical-symbol "##flsquare"))
  (define **iflsquare-sym (string->canonical-symbol "##iflsquare"))
  (define **flfloor-sym (string->canonical-symbol "##flfloor"))
  (define **iflfloor-sym (string->canonical-symbol "##iflfloor"))
  (define **flceiling-sym (string->canonical-symbol "##flceiling"))
  (define **iflceiling-sym (string->canonical-symbol "##iflceiling"))
  (define **fltruncate-sym (string->canonical-symbol "##fltruncate"))
  (define **ifltruncate-sym (string->canonical-symbol "##ifltruncate"))
  (define **flround-sym (string->canonical-symbol "##flround"))
  (define **iflround-sym (string->canonical-symbol "##iflround"))
  (define **flexp-sym (string->canonical-symbol "##flexp"))
  (define **iflexp-sym (string->canonical-symbol "##iflexp"))
  (define **fllog-sym (string->canonical-symbol "##fllog"))
  (define **ifllog-sym (string->canonical-symbol "##ifllog"))
  (define **flsin-sym (string->canonical-symbol "##flsin"))
  (define **iflsin-sym (string->canonical-symbol "##iflsin"))
  (define **flcos-sym (string->canonical-symbol "##flcos"))
  (define **iflcos-sym (string->canonical-symbol "##iflcos"))
  (define **fltan-sym (string->canonical-symbol "##fltan"))
  (define **ifltan-sym (string->canonical-symbol "##ifltan"))
  (define **flatan-sym (string->canonical-symbol "##flatan"))
  (define **iflatan-sym (string->canonical-symbol "##iflatan"))
  (define **flasin-sym (string->canonical-symbol "##flasin"))
  (define **iflasin-sym (string->canonical-symbol "##iflasin"))
  (define **flacos-sym (string->canonical-symbol "##flacos"))
  (define **iflacos-sym (string->canonical-symbol "##iflacos"))
  (define **flsinh-sym (string->canonical-symbol "##flsinh"))
  (define **iflsinh-sym (string->canonical-symbol "##iflsinh"))
  (define **flcosh-sym (string->canonical-symbol "##flcosh"))
  (define **iflcosh-sym (string->canonical-symbol "##iflcosh"))
  (define **fltanh-sym (string->canonical-symbol "##fltanh"))
  (define **ifltanh-sym (string->canonical-symbol "##ifltanh"))
  (define **flasinh-sym (string->canonical-symbol "##flasinh"))
  (define **iflasinh-sym (string->canonical-symbol "##iflasinh"))
  (define **flacosh-sym (string->canonical-symbol "##flacosh"))
  (define **iflacosh-sym (string->canonical-symbol "##iflacosh"))
  (define **flatanh-sym (string->canonical-symbol "##flatanh"))
  (define **iflatanh-sym (string->canonical-symbol "##iflatanh"))
  (define **flhypot-sym (string->canonical-symbol "##flhypot"))
  (define **iflhypot-sym (string->canonical-symbol "##iflhypot"))
  (define **flexpt-sym (string->canonical-symbol "##flexpt"))
  (define **iflexpt-sym (string->canonical-symbol "##iflexpt"))
  (define **flsqrt-sym (string->canonical-symbol "##flsqrt"))
  (define **iflsqrt-sym (string->canonical-symbol "##iflsqrt"))
  (define **flcopysign-sym (string->canonical-symbol "##flcopysign"))
  (define **iflcopysign-sym (string->canonical-symbol "##iflcopysign"))

  (define **fixnum->flonum-sym (string->canonical-symbol "##fixnum->flonum"))

  (define **possibly-eqv?-sym (string->canonical-symbol "##possibly-eqv?"))
  (define **possibly-equal?-sym (string->canonical-symbol "##possibly-equal?"))

  (define **ratnum?-sym (string->canonical-symbol "##ratnum?"))
  (define **ratnum-numerator-sym (string->canonical-symbol "##ratnum-numerator"))
  (define **ratnum-denominator-sym (string->canonical-symbol "##ratnum-denominator"))

  (define **cpxnum?-sym (string->canonical-symbol "##cpxnum?"))
  (define **cpxnum-real-sym (string->canonical-symbol "##cpxnum-real"))
  (define **cpxnum-imag-sym (string->canonical-symbol "##cpxnum-imag"))

  (define (gen-fixnum-case gen)
    (gen-validating-case (list **fixnum?-sym) gen))

  (define (gen-fixnum-division-case gen)
    (lambda (source
             env
             vars
             check-run-time-binding
             out-of-line
             fail)
      (gen-type-checks
       source
       env
       vars
       check-run-time-binding
       (list **fixnum?-sym)
       (gen-call-prim-notsafe source env
         **not-sym
         (list (gen-call-prim-notsafe source env
                 **eqv?-sym
                 (list (new-ref source env
                         (cadr vars))
                       (new-cst source env
                         0)))))
       (lambda ()
         (gen source env vars out-of-line))
       fail)))

  (define (gen-flonum-case gen)
    (gen-validating-case (list **flonum?-sym) gen))

  (define (gen-iflonum-case gen)
    (gen-validating-case (list **iflonum?-sym) gen))

  (define (gen-log-flonum-case gen flo?)
    (lambda (source
             env
             vars
             check-run-time-binding
             out-of-line
             fail)
      (gen-type-checks
       source
       env
       vars
       check-run-time-binding
       (list
        (case flo?
          ((iflonum) **iflonum?-sym)
          (else      **flonum?-sym)))
       (new-disj source env
         (gen-call-prim-vars-notsafe source env
           (case flo?
             ((iflonum) **iflnan?-sym)
             (else      **flnan?-sym))
           vars)
         (gen-call-prim-notsafe source env
           **not-sym
           (list (gen-call-prim-notsafe source env
                   **iflnegative?-sym ;; result is +1.0 or -1.0
                   (list (gen-call-prim-notsafe source env
                           (case flo?
                             ((iflonum) **iflcopysign-sym)
                             (else      **flcopysign-sym))
                           (list (new-cst source env
                                   (macro-inexact-+1))
                                 (new-ref source env
                                   (car vars)))))))))
       (lambda ()
         (gen source env vars out-of-line))
       fail)))

  (define (gen-expt-flonum-case gen flo?)
    (lambda (source
             env
             vars
             check-run-time-binding
             out-of-line
             fail)
      (gen-type-checks
       source
       env
       vars
       check-run-time-binding
       (list
        (case flo?
          ((iflonum) **iflonum?-sym)
          (else      **flonum?-sym)))
       (new-disj source env
         (gen-call-prim-notsafe source env
           **not-sym
           (list (gen-call-prim-vars-notsafe source env
                   (case flo?
                     ((iflonum) **iflnegative?-sym)
                     (else      **flnegative?-sym))
                   (list (car vars)))))
         (gen-call-prim-vars-notsafe source env
           (case flo?
             ((iflonum) **iflinteger?-sym)
             (else      **flinteger?-sym))
           (list (cadr vars))))
       (lambda ()
         (gen source env vars out-of-line))
       fail)))

  (define (gen-sqrt-flonum-case gen flo?)
    (lambda (source
             env
             vars
             check-run-time-binding
             out-of-line
             fail)
      (gen-type-checks
       source
       env
       vars
       check-run-time-binding
       (list
        (case flo?
          ((iflonum) **iflonum?-sym)
          (else      **flonum?-sym)))
       (gen-call-prim-notsafe source env
         **not-sym
         (list (gen-call-prim-vars-notsafe source env
                 (case flo?
                   ((iflonum) **iflnegative?-sym)
                   (else      **flnegative?-sym))
                 vars)))
       (lambda ()
         (gen source env vars out-of-line))
       fail)))

  (define (gen-finite-flonum-case gen flo?)
    (lambda (source
             env
             vars
             check-run-time-binding
             out-of-line
             fail)
      (gen-type-checks
       source
       env
       vars
       check-run-time-binding
       (list
        (case flo?
          ((iflonum) **iflonum?-sym)
          (else      **flonum?-sym)))
       (gen-call-prim-vars-notsafe source env
         (case flo?
           ((iflonum) **iflfinite?-sym)
           (else      **flfinite?-sym))
         vars)
       (lambda ()
         (gen source env vars out-of-line))
       fail)))

  (define (gen-asin-acos-atanh-flonum-case gen flo?)
    (lambda (source
             env
             vars
             check-run-time-binding
             out-of-line
             fail)
      (gen-type-checks
       source
       env
       vars
       check-run-time-binding
       (list
        (case flo?
          ((iflonum) **iflonum?-sym)
          (else      **flonum?-sym)))
       (and (= (length vars) 1)
            (new-conj source env
              (gen-call-prim-notsafe source env
                **not-sym
                (list (gen-call-prim-notsafe source env
                        (case flo?
                          ((iflonum) **ifl<-sym)
                          (else      **fl<-sym))
                        (list (new-cst source env
                                (macro-inexact-+1))
                              (new-ref source env
                                (car vars))))))
              (gen-call-prim-notsafe source env
                **not-sym
                (list (gen-call-prim-notsafe source env
                        (case flo?
                          ((iflonum) **ifl<-sym)
                          (else      **fl<-sym))
                        (list (new-ref source env
                                (car vars))
                              (new-cst source env
                                (macro-inexact--1))))))))
       (lambda ()
         (gen source env vars out-of-line))
       fail)))

  (define (gen-acosh-flonum-case gen flo?)
    (lambda (source
             env
             vars
             check-run-time-binding
             out-of-line
             fail)
      (gen-type-checks
       source
       env
       vars
       check-run-time-binding
       (list
        (case flo?
          ((iflonum) **iflonum?-sym)
          (else      **flonum?-sym)))
       (gen-call-prim-notsafe source env
         **not-sym
         (list (gen-call-prim-notsafe source env
                 (case flo?
                   ((iflonum) **ifl<-sym)
                   (else      **fl<-sym))
                 (list (new-ref source env
                                (car vars))
                       (new-cst source env
                         (macro-inexact-+1))))))
       (lambda ()
         (gen source env vars out-of-line))
       fail)))

  (define (gen-odd-even-flonum-case tests gen)
    (lambda (source
             env
             vars
             check-run-time-binding
             out-of-line
             fail)
      (gen-type-checks
       source
       env
       vars
       check-run-time-binding
       tests
       (gen-call-prim-vars-notsafe source env
         **flinteger?-sym
         vars)
       (lambda ()
         (gen source env vars out-of-line))
       fail)))

  (define (no-case source
                   env
                   vars
                   check-run-time-binding
                   out-of-line
                   fail)
    (fail))

  (define (make-fixflo-expander fixnum-case flonum-case iflonum-case)
    (lambda (ptree oper args generate-call check-run-time-binding)
      (let* ((source
              (node-source ptree))
             (env
              (node-env ptree))
             (mostly-arith
              (mostly-arith-implementation (var-name (ref-var oper)) env))
             (cases
              (cond ((eq? mostly-arith mostly-fixnum-sym)
                     (cons fixnum-case
                           no-case))
                    ((eq? mostly-arith mostly-flonum-sym)
                     (cons flonum-case
                           no-case))
                    ((eq? mostly-arith mostly-iflonum-sym)
                     (cons (or iflonum-case flonum-case)
                           no-case))
                    ((eq? mostly-arith mostly-fixnum-flonum-sym)
                     (cons fixnum-case
                           flonum-case))
                    ((eq? mostly-arith mostly-fixnum-iflonum-sym)
                     (cons fixnum-case
                           (or iflonum-case flonum-case)))
                    ((eq? mostly-arith mostly-flonum-fixnum-sym)
                     (cons flonum-case
                           fixnum-case))
                    ((eq? mostly-arith mostly-iflonum-fixnum-sym)
                     (cons (or iflonum-case flonum-case)
                           fixnum-case))
                    (else
                     (cons no-case
                           no-case)))))
        (if (and (eq? (car cases) no-case)
                 (eq? (cdr cases) no-case))
          #f
          (let ((vars (gen-temp-vars source args)))
            (gen-prc source env
              vars
              (let* ((generic-call
                      (lambda ()
                        (generate-call vars #f))) ;; handle other cases
                     (cases-expansion
                      ((car cases) source env
                       vars
                       (and (eq? (cdr cases) no-case)
                            check-run-time-binding)
                       generic-call
                       (lambda ()
                         ((cdr cases) source env
                          vars
                          (and (eq? (car cases) no-case)
                               check-run-time-binding)
                          generic-call
                          generic-call)))))
                (if (and check-run-time-binding
                         (not (eq? (car cases) no-case))
                         (not (eq? (cdr cases) no-case)))
                  (new-tst source env
                    (check-run-time-binding)
                    cases-expansion
                    (generic-call))
                  cases-expansion))))))))

  (define (make-fixnum-division-expander gen-case)
    (lambda (ptree oper args generate-call check-run-time-binding)
      (let* ((source
              (node-source ptree))
             (env
              (node-env ptree))
             (mostly-arith
              (mostly-arith-implementation (var-name (ref-var oper)) env)))
        (and (or (eq? mostly-arith mostly-fixnum-sym)
                 (eq? mostly-arith mostly-fixnum-flonum-sym)
                 (eq? mostly-arith mostly-fixnum-iflonum-sym)
                 (eq? mostly-arith mostly-flonum-fixnum-sym)
                 (eq? mostly-arith mostly-iflonum-fixnum-sym))
             (let ((vars
                    (gen-temp-vars source args)))
               (gen-prc source env
                 vars
                 (let ((generic-call
                        (lambda ()
                          (generate-call vars #f)))) ;; handle other cases
                   (gen-case source env
                     vars
                     check-run-time-binding
                     generic-call
                     generic-call))))))))

  (define (make-prim-generator prim)
    (lambda (source env vars out-of-line)
      (gen-call-prim-vars-notsafe source env prim vars)))

  (define (make-prim-generator-flonum flonum-prim iflonum-prim)
    (lambda (source env vars out-of-line)
      (gen-call-prim-vars-notsafe source env flonum-prim vars)))

  (define gen-fixnum-0
    (lambda (source env vars out-of-line)
      (new-cst source env
        0)))

  (define gen-fixnum-1
    (lambda (source env vars out-of-line)
      (new-cst source env
        1)))

  (define gen-flonum-0
    (lambda (source env vars out-of-line)
      (new-cst source env
        (macro-inexact-+0))))

  (define gen-flonum-1
    (lambda (source env vars out-of-line)
      (new-cst source env
        (macro-inexact-+1))))

  (define gen-first-arg
    (lambda (source env vars out-of-line)
      (new-ref source env
        (car vars))))


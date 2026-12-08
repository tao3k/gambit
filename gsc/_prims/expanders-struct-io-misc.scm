(define (setup-structure-primitives)

  (define **structure-direct-instance-of?-sym
    (string->canonical-symbol "##structure-direct-instance-of?"))

  (define **type-id-sym
    (string->canonical-symbol "##type-id"))

  (define **unchecked-structure-ref-sym
    (string->canonical-symbol "##unchecked-structure-ref"))

  (define **unchecked-structure-set!-sym
    (string->canonical-symbol "##unchecked-structure-set!"))

  (define **unchecked-structure-cas!-sym
    (string->canonical-symbol "##unchecked-structure-cas!"))

  (define (gen-structure-type-check source env obj-arg type-arg)
    (gen-call-prim-notsafe source env
      **structure-direct-instance-of?-sym
      (list (new-ref source env
              obj-arg)
            (gen-call-prim-vars-notsafe source env
              **type-id-sym
              (list type-arg)))))

  (define (make-ref-set!-cas!-expander kind)
    (lambda (ptree oper args generate-call check-run-time-binding)
      (let* ((source
              (node-source ptree))
             (env
              (node-env ptree))
             (vars
              (gen-temp-vars source args))
             (obj-var
              (list-ref vars 0))
             (type-var
              (list-ref vars (case kind ((ref) 2) ((set!) 3) (else 4))))
             (type-check
              (gen-structure-type-check source env obj-var type-var))
             (call-prim
              (gen-call-prim-vars-notsafe source env
                (case kind
                  ((ref)  **unchecked-structure-ref-sym)
                  ((set!) **unchecked-structure-set!-sym)
                  (else   **unchecked-structure-cas!-sym))
                vars)))
        (gen-prc source env
          vars
          (new-tst source env
            type-check
            call-prim
            (generate-call vars
                           (not check-run-time-binding)))))))

  (def-exp
   "##direct-structure-ref"
   (make-ref-set!-cas!-expander 'ref))

  (def-exp
   "##direct-structure-set!"
   (make-ref-set!-cas!-expander 'set!))

  (def-exp
   "##direct-structure-cas!"
   (make-ref-set!-cas!-expander 'cas!))
)

(define (setup-io-primitives)

  (define **peek-char0?-sym (string->canonical-symbol "##peek-char0?"))
  (define **peek-char1?-sym (string->canonical-symbol "##peek-char1?"))

  (define **read-char0?-sym (string->canonical-symbol "##read-char0?"))
  (define **read-char1?-sym (string->canonical-symbol "##read-char1?"))

  (define **write-char1?-sym (string->canonical-symbol "##write-char1?"))
  (define **write-char2?-sym (string->canonical-symbol "##write-char2?"))

  (define **char?-sym (string->canonical-symbol "##char?"))

  (define **char-input-port?-cached-sym (string->canonical-symbol "##char-input-port?-cached"))
  (define **char-output-port?-cached-sym (string->canonical-symbol "##char-output-port?-cached"))

  (def-exp "##peek-char0"
           (make-simple-expander
            (make-conditional-fast-path **peek-char0?-sym)))

  (def-exp "##peek-char1"
           (make-simple-expander
            (make-conditional-fast-path **peek-char1?-sym)))

  (def-exp "peek-char"
           (make-0-or-1-args-expander
            (gen-validating-case
             (list)
             (make-conditional-fixed-arity-generator
              **peek-char0?-sym))
            (gen-validating-case
             (list **char-input-port?-cached-sym)
             (make-conditional-fixed-arity-generator
              **peek-char1?-sym))))

  (def-exp "##read-char0"
           (make-simple-expander
            (make-conditional-fast-path **read-char0?-sym)))

  (def-exp "##read-char1"
           (make-simple-expander
            (make-conditional-fast-path **read-char1?-sym)))

  (def-exp "read-char"
           (make-0-or-1-args-expander
            (gen-validating-case
             (list)
             (make-conditional-fixed-arity-generator
              **read-char0?-sym))
            (gen-validating-case
             (list **char-input-port?-cached-sym)
             (make-conditional-fixed-arity-generator
              **read-char1?-sym))))

  (def-exp "##write-char1"
           (make-simple-expander
            (make-conditional-fast-path **write-char1?-sym)))

  (def-exp "##write-char2"
           (make-simple-expander
            (make-conditional-fast-path **write-char2?-sym)))

  (def-exp "write-char"
           (make-1-or-2-args-expander
            (gen-validating-case
             (list **char?-sym)
             (make-conditional-fixed-arity-generator
              **write-char1?-sym))
            (gen-validating-case
             (list **char?-sym **char-output-port?-cached-sym)
             (make-conditional-fixed-arity-generator
              **write-char2?-sym))))
)

(define (setup-misc-primitives)

  (define **symbol->string?-sym (string->canonical-symbol "##symbol->string?"))
  (define **symbol?-sym (string->canonical-symbol "##symbol?"))
  (define **procedure?-sym (string->canonical-symbol "##procedure?"))
  (define **values?-sym (string->canonical-symbol "##values?"))
  (define **values-length-sym (string->canonical-symbol "##values-length"))
  (define **values-ref-sym (string->canonical-symbol "##values-ref"))
  (define **call-with-values-sym (string->canonical-symbol "##call-with-values"))
  (define **fx=-sym (string->canonical-symbol "##fx="))

  (define (make-call-with-values-expander unsafe?)
    (lambda (ptree oper args generate-call check-run-time-binding)
      (if (not (= (length args) 2))
          #f
          (let* ((p-arg (car args))
                 (c-arg (cadr args))
                 (p-zero?
                  (and (prc? p-arg)
                       (prc-req-and-opt-parms-only? p-arg)
                       (null? (prc-opts p-arg))
                       (null? (prc-parms p-arg))))
                 (fixed-k
                  (and (prc? c-arg)
                       (prc-req-and-opt-parms-only? c-arg)
                       (null? (prc-opts c-arg))
                       (let ((n (length (prc-parms c-arg))))
                         (and (<= n 3) n)))))
            (if (not fixed-k)
                #f
                (let* ((source (node-source ptree))
                       (env (node-env ptree))
                       (vars (gen-temp-vars source args))
                       (p-var (car vars))
                       (c-var (cadr vars))
                       (r-var (new-temp-variable source 'results))
                       (known-proc?
                        (lambda (arg)
                          (or (prc? arg)
                              (and (cst? arg) (proc-obj? (cst-val arg)))))))

                  ;; Wrap c-var in a cold eta-closure so c-var itself only ever
                  ;; appears in direct-call operator position (allowing Gambit's
                  ;; lambda-lifter to eliminate consumer closure allocation on
                  ;; the hot path with zero code duplication).
                  (define (gen-c-eta)
                    (let ((cvars (let loop ((i 0) (acc '()))
                                   (if (= i fixed-k)
                                       (reverse acc)
                                       (loop (+ i 1)
                                             (cons (new-temp-variable source 'v) acc))))))
                      (gen-prc source env
                        cvars
                        (new-call source env
                          (new-ref source env c-var)
                          (map (lambda (v) (new-ref source env v)) cvars)))))

                  (define (gen-p-eta)
                    (if p-zero?
                        (gen-prc source env
                          '()
                          (new-call source env (new-ref source env p-var) '()))
                        (new-ref source env p-var)))

                  (define (gen-fallback)
                    ;; Bind eta-wrapper to a temp ref so epc sees ref? (not prc?)
                    ;; and stops expanding while keeping c-var strictly in call position.
                    (let ((f-var (new-temp-variable source 'cwv-f)))
                      (new-call source env
                        (gen-prc source env
                          (list f-var)
                          (gen-call-prim-notsafe source env **call-with-values-sym
                            (list (gen-prc source env '() (new-ref source env r-var))
                                  (new-ref source env f-var))))
                        (list (gen-c-eta)))))

                  (define (gen-rtb-fallback)
                    (new-call source env
                      (new-ref (node-source oper)
                               (remove-std-ext-rt-bindings (node-env oper))
                               (ref-var oper))
                      (list (gen-p-eta) (gen-c-eta))))

                  (define (gen-vref i)
                    (gen-call-prim-notsafe source env **values-ref-sym
                      (list (new-ref source env r-var)
                            (new-cst source env i))))

                  (define (gen-dispatch)
                    (new-call source env
                      (gen-prc source env
                        (list r-var)
                        (cond
                          ((= fixed-k 1)
                           (new-tst source env
                             (gen-call-prim-vars-notsafe source env **values?-sym (list r-var))
                             (gen-fallback)
                             (new-call source env
                               (new-ref source env c-var)
                               (list (new-ref source env r-var)))))
                          ((= fixed-k 2)
                           (new-tst source env
                             (new-conj source env
                               (gen-call-prim-vars-notsafe source env **values?-sym (list r-var))
                               (gen-call-prim-notsafe source env **fx=-sym
                                 (list (gen-call-prim-vars-notsafe source env **values-length-sym (list r-var))
                                       (new-cst source env 2))))
                             (new-call source env
                               (new-ref source env c-var)
                               (list (gen-vref 0) (gen-vref 1)))
                             (gen-fallback)))
                          ((= fixed-k 3)
                           (new-tst source env
                             (new-conj source env
                               (gen-call-prim-vars-notsafe source env **values?-sym (list r-var))
                               (gen-call-prim-notsafe source env **fx=-sym
                                 (list (gen-call-prim-vars-notsafe source env **values-length-sym (list r-var))
                                       (new-cst source env 3))))
                             (new-call source env
                               (new-ref source env c-var)
                               (list (gen-vref 0) (gen-vref 1) (gen-vref 2)))
                             (gen-fallback)))
                          (else ;; fixed-k == 0
                           (new-tst source env
                             (new-conj source env
                               (gen-call-prim-vars-notsafe source env **values?-sym (list r-var))
                               (gen-call-prim-notsafe source env **fx=-sym
                                 (list (gen-call-prim-vars-notsafe source env **values-length-sym (list r-var))
                                       (new-cst source env 0))))
                             (new-call source env (new-ref source env c-var) '())
                             (gen-fallback)))))
                      (list (new-call source env (new-ref source env p-var) '()))))

                  (let* ((need-check? (and (not unsafe?) (safe? env)))
                         (check-p (and need-check?
                                       (not (known-proc? p-arg))
                                       (gen-call-prim-vars-notsafe source env **procedure?-sym (list p-var))))
                         (check-c (and need-check?
                                       (not (known-proc? c-arg))
                                       (gen-call-prim-vars-notsafe source env **procedure?-sym (list c-var))))
                         (check-proc (cond ((and check-p check-c) (new-conj source env check-p check-c))
                                           (check-p check-p)
                                           (else check-c))))
                    (gen-prc source env
                      vars
                      (if (or check-run-time-binding check-proc)
                          (new-tst source env
                            (cond ((and check-run-time-binding check-proc)
                                   (new-conj source env (check-run-time-binding) check-proc))
                                  (check-run-time-binding (check-run-time-binding))
                                  (else check-proc))
                            (gen-dispatch)
                            (if (and check-run-time-binding (ref? oper))
                                (gen-rtb-fallback)
                                (generate-call vars (not check-run-time-binding))))
                          (gen-dispatch))))))))))

  (def-exp "##call-with-values" (make-call-with-values-expander #t))
  (def-exp "call-with-values"   (make-call-with-values-expander #f))

  (def-exp "##symbol->string"
           (make-simple-expander
            (gen-validating-case
             #f
             (make-conditional-fixed-arity-generator **symbol->string?-sym))))

  (def-exp "symbol->string"
           (make-simple-expander
            (gen-validating-case
             (list **symbol?-sym)
             (make-conditional-fixed-arity-generator **symbol->string?-sym))))

)

(setup-list-primitives)
(setup-numeric-primitives)
(setup-char-primitives)
(setup-vector-primitives)
(setup-structure-primitives)
(setup-io-primitives)
(setup-misc-primitives)


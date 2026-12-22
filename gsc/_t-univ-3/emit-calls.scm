(define (univ-emit-call-aux ctx expr params)
  (if (eq? (target-name (ctx-target ctx)) 'ruby)
      (univ-emit-apply-aux ctx expr params "[" "]")
      (univ-emit-apply-aux ctx expr params "(" ")")))

(define (univ-emit-apply ctx expr params)
  (univ-emit-apply-aux ctx expr params "(" ")"))

(define (univ-emit-apply-aux ctx expr params open close)
  (^ expr
     open
     (univ-separated-list "," params)
     close))

(define (univ-emit-this ctx)
  (case (target-name (ctx-target ctx))

    ((js java go)
     "this") ;; this is a normal identifier in go

    ((php)
     "$this")

    ((python ruby)
     "self")

    (else
     (compiler-internal-error
      "univ-emit-this, unknown target"))))

(define (univ-emit-new ctx type . params)
  (univ-emit-new* ctx (^type (list 'nonptr type)) params))

(define (univ-emit-new* ctx class params)
  (case (target-name (ctx-target ctx))

    ((go)
     (^ "&" (^construct* class params)))

    (else
     (^construct* class params))))

(define (univ-emit-construct ctx type . params)
  (univ-emit-construct* ctx (^type (list 'nonptr type)) params))

(define (univ-emit-construct* ctx class params)
  (case (target-name (ctx-target ctx))

    ((js php java)
     (^parens-php (^ "new " (^apply class params))))

    ((python)
     (^apply class params))

    ((ruby)
     (^apply (^ class ".new") params))

    ((go)
     (^ class "{" (univ-separated-list "," params) "}"))

    (else
     (compiler-internal-error
      "univ-emit-consruct*, unknown target"))))

(define (univ-emit-typeof ctx type expr)
  (case (target-name (ctx-target ctx))

    ((js)
     (^= (^ "typeof " expr) (^str type)))

    (else
     (compiler-internal-error
      "univ-emit-typeof, unknown target"))))

(define (univ-emit-instanceof ctx class expr)
  (case (target-name (ctx-target ctx))

    ((js java)
     (^ expr " instanceof " class))

    ((php)
     ;; PHP raises a syntax error when expr is a constant, so this case
     ;; is handled specially by generating (0?0:expr) which fools the compiler
     (^ (if (univ-box? expr)
            (^if-expr 'int (^int 0) (^int 0) expr)
            expr)
        " instanceof "
        class))

    ((python)
     (^call-prim "isinstance" expr class))

    ((ruby)
     (^ expr ".kind_of?(" class ")"))

    ((go)
     (^ "~~~TODO3:univ-emit-instanceof~~~"))

    (else
     (compiler-internal-error
      "univ-emit-instanceof, unknown target"))))

(define (univ-emit-host-primitive? ctx expr)
  (case (target-name (ctx-target ctx))

    ((python)
     (^ "(type(" expr ") == int or type(" expr ") == float or type(" expr ") == bool or " expr " is None)"))

    ((php)
     (^not
      (^call-prim 'is_object expr)))

    (else
     (compiler-internal-error
      "univ-emit-host-primitive?, unknown target"))))

(define (univ-throw ctx expr)
  (case (target-name (ctx-target ctx))

    ((js php)
     (^ "throw " expr ";\n"))

    ((python)
     (^ "raise Exception(" expr ")\n"))

    ((ruby)
     (^ "raise " expr "\n"))

    ((go)
     (^ "~~~TODO3:univ-throw~~~"))

    (else
     (compiler-internal-error
      "univ-throw, unknown target"))))

(define (univ-fxquotient ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js)
     (^ (^parens (^/ expr1 expr2)) " | 0"))

    ((php)
     (^float-toint (^/ expr1 expr2)))

    ((python ruby)
     (^float-toint (^parens (^/ (^float-fromint expr1) (^float-fromint expr2)))))

    ((java)
     (^/ expr1 expr2))

    ((go)
     (^ "~~~TODO3:univ-fxquotient~~~"))

    (else
     (compiler-internal-error
      "univ-fxquotient, unknown target"))))

(define (univ-fxmodulo ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php java)
     (^ (^parens (^ (^parens (^ expr1 " % " expr2)) " + " expr2)) " % " expr2))

    ((python ruby)
     (^ expr1 " % " expr2))

    ((go)
     (^ "~~~TODO3:univ-fxmodulo~~~"))

    (else
     (compiler-internal-error
      "univ-fxmodulo, unknown target"))))

(define (univ-fxremainder ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php java)
     (^ expr1 " % " expr2))

    ((python)
     (^- expr1
         (^* (^call-prim "int" (^/ (^call-prim "float" expr1)
                                   (^call-prim "float" expr2)))
             expr2)))

    ((ruby)
     (^ expr1 ".remainder(" expr2 ")"))

    ((go)
     (^ "~~~TODO3:univ-fxremainder~~~"))

    (else
     (compiler-internal-error
      "univ-fxremainder, unknown target"))))

(define (univ-define-prim
         name-or-names
         proc-safe?
         apply-gen
         #!optional
         (ifjump-gen #f)
         (jump-gen #f))

  (define (def-prim name)
    (let ((prim (univ-prim-info* (string->canonical-symbol name))))

      (if apply-gen
          (begin

            (proc-obj-inlinable?-set!
             prim
             (lambda (env)
               (or proc-safe?
                   (not (safe? env)))))

            (proc-obj-inline-set! prim apply-gen)))

      (if ifjump-gen
          (begin

            (proc-obj-testable?-set!
             prim
             (lambda (env)
               (or proc-safe?
                   (not (safe? env)))))

            (proc-obj-test-set! prim ifjump-gen)))

      (if jump-gen
          (begin

            (proc-obj-jump-inlinable?-set!
             prim
             (lambda (env)
               #t))

            (proc-obj-jump-inline-set!
             prim
             jump-gen)))))

  (if (pair? name-or-names)
      (for-each def-prim name-or-names)
      (def-prim name-or-names)))

(define (univ-define-prim-bool name-or-names proc-safe? ifjump-gen)
  (univ-define-prim
   name-or-names
   proc-safe?
   (lambda (ctx return . opnds)
     (apply ifjump-gen
            (cons ctx
                  (cons (lambda (result)
                          (return
                           (^boolean-box
                            (if (or (eq? result #f) (eq? result #t))
                                (^bool result)
                                result))))
                        opnds))))
   ifjump-gen))

;; =============================================================================

;;; Primitive procedures

;; TODO move elsewhere
(define (univ-fold-left
         op0
         op1
         op2
         #!optional
         (unbox (lambda (ctx x) x))
         (box (lambda (ctx x) x)))
  (make-translated-operand-generator
   (lambda (ctx return . args)
     (return
      (cond ((null? args)
             (box ctx (op0 ctx)))
            ((null? (cdr args))
             (box ctx (op1 ctx (unbox ctx (car args)))))
            (else
             (let loop ((lst (cddr args))
                        (res (op2 ctx
                                  (unbox ctx (car args))
                                  (unbox ctx (cadr args)))))
               (if (null? lst)
                   (box ctx res)
                   (loop (cdr lst)
                         (op2 ctx
                              (^parens res)
                              (unbox ctx (car lst))))))))))))

(define (univ-fold-left-compare
         op0
         op1
         op2
         #!optional
         (unbox (lambda (ctx x) x))
         (box (lambda (ctx x) x)))
  (make-translated-operand-generator
   (lambda (ctx return . args)
     (return
      (cond ((null? args)
             (box ctx (op0 ctx)))
            ((null? (cdr args))
             (box ctx (op1 ctx (unbox ctx (car args)))))
            (else
             (let loop ((lst (cdr args))
                        (res (op2 ctx
                                  (unbox ctx (car args))
                                  (unbox ctx (cadr args)))))
               (let ((rest (cdr lst)))
                 (if (null? rest)
                     (box ctx res)
                     (loop rest
                           (^&& (^parens res)
                                (op2 ctx
                                     (unbox ctx (car lst))
                                     (unbox ctx (car rest))))))))))))))

(define (univ-fold-select op2) ;; keep the first argument when op2 is true
  (make-translated-operand-generator
   (lambda (ctx return arg1 . args)
     (let loop ((lst args)
                (res arg1))
       (if (null? lst)
           (return res)
           (loop (cdr lst)
                 (^parens
                  (^if-expr 'scmobj
                            (op2 ctx res (car lst))
                            res
                            (car lst)))))))))

(define (make-translated-operand-generator proc)
  (lambda (ctx return opnds)
    (apply proc (cons ctx (cons return (univ-emit-getopnds ctx opnds))))))

;;;============================================================================

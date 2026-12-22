;;----------------------------------------------------------------------------

(define (univ-class
         root-name
         properties
         extends
         class-fields
         instance-fields
         class-methods
         instance-methods
         class-classes
         constructor
         inits)
  (vector 'class
          root-name
          properties
          extends
          class-fields
          instance-fields
          class-methods
          instance-methods
          class-classes
          constructor
          inits))

(define (univ-class-root-name class-descr)        (vector-ref class-descr 1))
(define (univ-class-properties class-descr)       (vector-ref class-descr 2))
(define (univ-class-extends class-descr)          (vector-ref class-descr 3))
(define (univ-class-class-fields class-descr)     (vector-ref class-descr 4))
(define (univ-class-instance-fields class-descr)  (vector-ref class-descr 5))
(define (univ-class-class-methods class-descr)    (vector-ref class-descr 6))
(define (univ-class-instance-methods class-descr) (vector-ref class-descr 7))
(define (univ-class-class-classes class-descr)    (vector-ref class-descr 8))
(define (univ-class-constructor class-descr)      (vector-ref class-descr 9))
(define (univ-class-inits class-descr)            (vector-ref class-descr 10))

(define (univ-method
         name
         properties
         result-type
         params
         #!optional
         (attribs '())
         (body #f)
         (modifier #f))
  (vector 'method
          name
          properties
          result-type
          params
          attribs
          body
          modifier))

(define (univ-method-name method-descr)        (vector-ref method-descr 1))
(define (univ-method-properties method-descr)  (vector-ref method-descr 2))
(define (univ-method-result-type method-descr) (vector-ref method-descr 3))
(define (univ-method-params method-descr)      (vector-ref method-descr 4))
(define (univ-method-attribs method-descr)     (vector-ref method-descr 5))
(define (univ-method-body method-descr)        (vector-ref method-descr 6))
(define (univ-method-modifier method-descr)    (vector-ref method-descr 7))

(define (univ-method? x) (eq? (vector-ref x 0) 'method))

(define (univ-field name type #!optional (init #f) (properties '()))
  (vector 'field name properties type init))

(define (univ-field-name field-descr)       (vector-ref field-descr 1))
(define (univ-field-properties field-descr) (vector-ref field-descr 2))
(define (univ-field-type field-descr)       (vector-ref field-descr 3))
(define (univ-field-init field-descr)       (vector-ref field-descr 4))

(define (univ-field-inherited? field-descr)
  (memq 'inherited (univ-field-properties field-descr)))

(define (univ-decl-properties decl) (vector-ref decl 2))

(define (univ-def-kind x) (if (vector? x) (vector-ref x 0) 'init))

(define (univ-rename-fields ctx fields)
  (map (lambda (f)
         (univ-field (univ-field-rename ctx (univ-field-name f))
                     (univ-field-type f)
                     (univ-field-init f)
                     (univ-field-properties f)))
       fields))

;;----------------------------------------------------------------------------

(define univ-rtlib-feature-table (make-table))

(define (univ-rtlib-feature ctx feature)
  (let ((f (table-ref univ-rtlib-feature-table feature #f)))
    (if f
        ((vector-ref f 1) ctx feature)
        (old-univ-rtlib-feature ctx feature))))

(define (univ-define-rtlib-feature name feature)
  (table-set! univ-rtlib-feature-table name (vector 'field feature)))

(let () ;; univ-rtlib-features definitions

  (define (rts-class
           ctx
           root-name
           properties
           extends
           class-fields
           instance-fields
           class-methods
           instance-methods
           class-classes
           constructor
           inits)
    (if extends (^type extends))
    (univ-add-class
     (univ-make-empty-defs)
     (univ-class
      (^rts-class root-name)
      properties
      (cond ;; extends
       ((and (pair? extends)
             (eq? (car extends) 'prim))
        (cadr extends))
       ((and extends
             (or (eq? (target-name (ctx-target ctx)) 'java)
                 (not (eq? extends 'scmobj))))
        (^rts-class-use extends))
       (else
        #f))
      class-fields
      instance-fields
      class-methods
      instance-methods
      class-classes
      constructor
      inits)))

  (define (rts-method
           ctx
           name
           properties
           result-type
           params
           header
           attribs
           gen-body)
    (^type result-type)
    (for-each (lambda (param) (^type (univ-field-type param))) params)
    (univ-add-method
     (univ-make-empty-defs)
     (univ-method
      (univ-emit-rts-method ctx
                            (univ-rts-method-low-level-name ctx name)
                            (memq 'public properties))
      properties
      result-type
      params
      attribs
      (univ-emit-fn-body ctx header gen-body))))

  (define (rts-field ctx name type #!optional (init #f) (properties '()))
    (^type type)
    (univ-add-field
     (univ-make-empty-defs)
     (univ-field (univ-rts-field-low-level-name ctx name)
                 type
                 init
                 properties)))

  (define (rts-init init)
    (univ-add-init
     (univ-make-empty-defs)
     init))

  (define (continuation-capture-procedure ctx nb-args thread-save?)
    (let ((nb-stacked (max 0 (- nb-args (univ-nb-arg-regs ctx)))))
      (univ-jumpable-declaration-defs
       ctx
       #t
       (string->symbol
        (string-append
         (if thread-save?
             "thread_save"
             "continuation_capture")
         (number->string nb-args)))
       'entrypt
       '()
       '()
       (univ-emit-fn-body
        ctx
        "\n"
        (lambda (ctx)
          (^ (if (= nb-stacked 0)
                 (^var-declaration
                  'scmobj
                  (^local-var (^ 'arg 1))
                  (^getreg 1))
                 (univ-foldr-range
                  1
                  nb-stacked
                  (^)
                  (lambda (i rest)
                    (^ rest
                       (^pop (lambda (expr)
                               (^var-declaration
                                'scmobj
                                (^local-var (^ 'arg i))
                                expr)))))))

             (^setreg 0
                      (^call-prim
                       (^rts-method-use 'heapify_cont)
                       (^cast* 'returnpt
                               (^getreg 0))))

             (let ((frame
                    (^cast* 'frame
                            (^array-index
                             (gvm-state-stack-use ctx 'rd)
                             (^int 0)))))

               (^ (if thread-save?

                      (^assign
                       (^field 'frame
                               (^cast* 'continuation
                                       (^structure-ref
                                        (gvm-state-current-thread ctx)
                                        univ-thread-cont-slot)))
                       frame)

                      (^))

                  (let ((result
                         (if thread-save?
                             (gvm-state-current-thread ctx)
                             (^new-continuation
                              frame
                              (^structure-ref (gvm-state-current-thread ctx)
                                              univ-thread-denv-slot)))))

                    (if (= nb-stacked 0)
                        (^setreg 1 result)
                        (univ-foldr-range
                         1
                         nb-stacked
                         (^)
                         (lambda (i rest)
                           (^ (^push (if (= i 1) result (^local-var (^ 'arg i))))
                              rest)))))))

             (^setnargs nb-args)

             (^return-jump
              (^cast*-jumpable (^local-var (^ 'arg 1))))))))))

  (define (continuation-restore ctx cont thread-restore?)
    (^
     (^assign
      (^array-index
       (gvm-state-stack-use ctx 'rd)
       (^int 0))
      (^field 'frame cont))

     (if thread-restore?
         (^assign ;; avoid space leak
          (^field 'frame cont)
          (^null))
         (let ((temp (^local-var 'temp))
               (thread (^local-var 'thread)))
           (^
            ;; change the thread's denv
            (^var-declaration
             'scmobj
             temp
             (^field 'denv cont))
            (^var-declaration
             'scmobj
             thread
             (gvm-state-current-thread ctx))
            (^structure-set! thread
                             univ-thread-denv-slot
                             temp)
            ;; flush the denv cache
            (^assign
             temp
             (^vector-ref
              (^vector-ref temp (^int univ-denv-local))
              (^int univ-env-name-val)))
            (^structure-set! thread
                             univ-thread-denv-cache1-slot
                             temp)
            (^structure-set! thread
                             univ-thread-denv-cache2-slot
                             temp)
            (^structure-set! thread
                             univ-thread-denv-cache3-slot
                             temp))))

     (^assign
      (gvm-state-sp-use ctx 'wr)
      0)

     (^setreg 0 (^rts-jumpable-use 'underflow))))

  (define (continuation-graft-no-winding-procedure ctx nb-args thread-restore?)
    (univ-jumpable-declaration-defs
     ctx
     #t
     (string->symbol
      (string-append
       (if thread-restore?
           "thread_restore"
           "continuation_graft_no_winding")
       (number->string nb-args)))
     'entrypt
     '()
     '()
     (univ-emit-fn-body
      ctx
      "\n"
      (lambda (ctx)
        (let* ((nb-stacked
                (max 0 (- nb-args (univ-nb-arg-regs ctx))))
               (new-nb-args
                (- nb-args 2))
               (new-nb-stacked
                (max 0 (- new-nb-args (univ-nb-arg-regs ctx))))
               (arg1
                (^local-var (^ 'arg 1)))
               (cont
                (^cast* 'continuation arg1)))
          (^ (univ-foldr-range
              1
              (max 2 (- nb-args (univ-nb-arg-regs ctx)))
              (^)
              (lambda (i rest)
                (^ rest
                   (^var-declaration
                    'scmobj
                    (^local-var (^ 'arg i))
                    (let ((x (- i nb-stacked)))
                      (if (>= x 1)
                          (^getreg x)
                          (^getstk x)))))))

             (if thread-restore?
                 (^ (^assign (gvm-state-current-thread ctx)
                             arg1)
                    (^assign arg1
                             (^structure-ref arg1 univ-thread-cont-slot)))
                 (^))

             (continuation-restore ctx cont thread-restore?)

             (univ-foldr-range
              1
              new-nb-stacked
              (^)
              (lambda (i rest)
                (^ (^push (^local-var (^ 'arg (+ i 2))))
                   rest)))

             (if (= new-nb-stacked (- nb-stacked 2))
                 (^)
                 (univ-foldr-range
                  (+ new-nb-stacked 1)
                  new-nb-args
                  (^)
                  (lambda (i rest)
                    (^ (^setreg (- i new-nb-stacked)
                                (^getreg (- i (- nb-stacked 2))))
                       rest))))

             (^setnargs new-nb-args)

             (^return
              (^cast*-jumpable (^local-var (^ 'arg 2))))))))))

  (define (continuation-return-no-winding-procedure ctx nb-args)
    (univ-jumpable-declaration-defs
     ctx
     #t
     (string->symbol
      (string-append
       "continuation_return_no_winding"
       (number->string nb-args)))
     'entrypt
     '()
     '()
     (univ-emit-fn-body
      ctx
      "\n"
      (lambda (ctx)
        (let* ((nb-stacked
                (max 0 (- nb-args (univ-nb-arg-regs ctx))))
               (underflow
                (^rts-jumpable-use 'underflow))
               (cont
                (^local-var 'cont)))
          (^ (^var-declaration
              'continuation
              cont
              (^cast* 'continuation
                      (let ((x (- 1 nb-stacked)))
                        (if (>= x 1)
                            (^getreg x)
                            (^getstk x)))))

             (continuation-restore ctx cont #f)

             (let ((x (- 2 nb-stacked)))
               (if (= x 1)
                   (^)
                   (^setreg 1 (^getreg x))))

             (^return underflow)))))))

  (define (apply-procedure ctx nb-args)
    (univ-jumpable-declaration-defs
     ctx
     #t
     (string->symbol
      (string-append
       "apply"
       (number->string nb-args)))
     'entrypt
     '()
     '()
     (univ-emit-fn-body
      ctx
      "\n"
      (lambda (ctx)
        (^ (univ-pop-args-to-vars ctx nb-args)

           (univ-foldr-range
            2
            (- nb-args 1)
            (^)
            (lambda (i rest)
              (^ (^push (^local-var (^ 'arg i)))
                 rest)))

           (^setnargs (- nb-args 2))

           (let ((args (^local-var (^ 'arg nb-args))))
             (^while (^pair? args)
                     (^ (^push (^getcar args))
                        (^assign args (^getcdr args))
                        (^inc-by (gvm-state-nargs-use ctx 'rdwr)
                                 1))))

           (univ-pop-args-to-regs ctx 0)

           (^return
            (^cast*-jumpable (^local-var (^ 'arg 1)))))))))
  ;; --

  (define (univ-rtlib-feature-method
           properties
           result-type
           params
           header
           attribs
           gen-body)
    (lambda (ctx feature)
      (rts-method
       ctx
       feature
       properties
       result-type
       params
       header
       attribs
       gen-body)))

  (define (univ-rtlib-feature-class
           #!optional
           (properties '())
           (extends #f)
           (class-fields '())
           (instance-fields '())
           (class-methods '())
           (instance-methods (lambda (ctx) '()))
           (class-classes '())
           (constructor #f)
           (inits '()))
    (lambda (ctx feature)
      (rts-class ctx
                 feature
                 properties
                 extends
                 (univ-rename-fields ctx class-fields)
                 (univ-rename-fields ctx instance-fields)
                 class-methods
                 (instance-methods ctx)
                 class-classes
                 constructor
                 inits)))

  (define (univ-rtlib-feature-field type init)
    (lambda (ctx feature)
      (rts-field ctx feature type (init ctx) '(public))))

  (define (univ-rtlib-feature-field-priv type init)
    (lambda (ctx feature)
      (rts-field ctx feature type (init ctx) '())))

  (define poll-interval 100)

  ;; small so that code with interrupts disabled does not delay polling
  (define unwind-interval 7)

  ;;---------------------------------------------------------------------------

  ;; GVM registers

  (for-each
   (lambda (reg)
     (univ-define-rtlib-feature
      reg
      (univ-rtlib-feature-field 'scmobj
                                (lambda (ctx)
                                  (^void)))))
   '(r0 r1 r2 r3 r4))

  ;;---------------------------------------------------------------------------

  ;; Control point initialization

  (univ-define-rtlib-feature 'current_parententrypt
   (univ-rtlib-feature-field 'parententrypt
                             (lambda (ctx)
                               (^null))))

  (univ-define-rtlib-feature 'ctrlpt_init
   (univ-rtlib-feature-method
    '(public)
    'noresult
    (list (univ-field 'cp 'ctrlpt))
    "\n"
    '()
    (lambda (ctx)
      (let ((cp (^local-var 'cp))
            (parent (^local-var 'parent))
            (ctrlpts (^local-var 'ctrlpts)))
        (^ (^var-declaration 'parententrypt
                             parent
                             (^rts-field-use 'current_parententrypt))
           (^assign (^field 'parent cp)
                    parent)
           (^if (^null? parent)
                (^assign (^field 'id cp)
                         (^int 0))
                (^ (^var-declaration '(array ctrlpt)
                                     ctrlpts
                                     (^field 'ctrlpts parent))
                   (^assign (^field 'id cp)
                            (^array-length ctrlpts))
                   (^array-push! ctrlpts cp))))))))

  (univ-define-rtlib-feature 'returnpt_init
   (univ-rtlib-feature-method
    '(public)
    'noresult
    (list (univ-field 'cp 'returnpt)
          (univ-field 'fs 'int)
          (univ-field 'link 'int))
    "\n"
    '()
    (lambda (ctx)
      (if (eq? 'js (target-name (ctx-target ctx)))
          (univ-use-rtlib ctx 'current_parententrypt))
      (let ((cp (^local-var 'cp))
            (parent (^local-var 'parent))
            (ctrlpts (^local-var 'ctrlpts))
            (fs (^local-var 'fs))
            (link (^local-var 'link)))
        (^ (^var-declaration 'parententrypt
                             parent
                             (^rts-field-use 'current_parententrypt))
           (^assign (^field 'parent cp)
                    parent)
           (^if (^null? parent)
                (^assign (^field 'id cp)
                         (^int 0))
                (^ (^var-declaration '(array ctrlpt)
                                     ctrlpts
                                     (^field 'ctrlpts parent))
                   (^assign (^field 'id cp)
                            (^array-length ctrlpts))
                   (^array-push! ctrlpts cp)))
           (^assign (^field 'fs cp) fs)
           (^assign (^field 'link cp) link))))))

  (univ-define-rtlib-feature 'entrypt_init
   (univ-rtlib-feature-method
    '(public)
    'noresult
    (list (univ-field 'cp 'entrypt)
          (univ-field 'nfree 'int))
    "\n"
    '()
    (lambda (ctx)
      (let ((cp (^local-var 'cp))
            (parent (^local-var 'parent))
            (ctrlpts (^local-var 'ctrlpts))
            (nfree (^local-var 'nfree)))
        (^ (^var-declaration 'parententrypt
                             parent
                             (^rts-field-use 'current_parententrypt))
           (^assign (^field 'parent cp)
                    parent)
           (^if (^null? parent)
                (^assign (^field 'id cp)
                         (^int 0))
                (^ (^var-declaration '(array ctrlpt)
                                     ctrlpts
                                     (^field 'ctrlpts parent))
                   (^assign (^field 'id cp)
                            (^array-length ctrlpts))
                   (^array-push! ctrlpts cp)))
           (^assign (^field 'nfree cp) nfree))))))

  (univ-define-rtlib-feature 'parententrypt_init
   (univ-rtlib-feature-method
    '(public)
    'noresult
    (list (univ-field 'cp 'parententrypt)
          (univ-field 'nfree 'int)
          (univ-field 'name 'symbol)
          (univ-field 'info 'scmobj)
          (univ-field 'prim 'bool))
    "\n"
    '()
    (lambda (ctx)
      (let ((cp (^local-var 'cp))
            (nfree (^local-var 'nfree))
            (name (^local-var 'name))
            (info (^local-var 'info))
            (prim (^local-var 'prim)))
        (^ (^assign (^field 'id cp) (^int 0))
           (^assign (^field 'parent cp) cp)
           (^assign (^field 'nfree cp) nfree)
           (^assign (^field 'name cp) name)
           (^assign (^field 'ctrlpts cp)
                    (^array-literal '(array ctrlpt) (list cp)))
           (^assign (^field 'info cp) info)
           (^assign (^field 'prim cp) prim)
           (^glo-var-primitive-set! name cp)
           (^if prim
                (^glo-var-set! name cp)) ;; implicit definition of global var
           (^assign (^rts-field-use 'current_parententrypt)
                    cp))))))

  (univ-define-rtlib-feature 'peps
   (univ-rtlib-feature-field '(dict str parententrypt)
                             (lambda (ctx)
                               (^empty-dict '(dict str parententrypt)))))

  ;;---------------------------------------------------------------------------

  ;; Global variables dictionary

  (univ-define-rtlib-feature 'glo
   (univ-rtlib-feature-field '(dict str scmobj)
                             (lambda (ctx)
                               (^empty-dict '(dict str scmobj)))))

  ;;---------------------------------------------------------------------------

  ;; GVM stack

  (univ-define-rtlib-feature 'sp
   (univ-rtlib-feature-field 'int
                             (lambda (ctx)
                               (^int -1))))

  (univ-define-rtlib-feature 'stack
   (univ-rtlib-feature-field
    '(array scmobj)
    (lambda (ctx)
      (case (target-name (ctx-target ctx))
        ((js php python ruby)
         (^extensible-array-literal 'scmobj '()))
        ((java go)
         (^new-array 'scmobj 10000))
        (else
         (compiler-internal-error
          "stack, unknown target"))))))

  (univ-define-rtlib-feature 'heapify_cont
   (univ-rtlib-feature-method
    '(public)
    'returnpt
    (list (univ-field 'ra 'returnpt))
    "\n"
    '()
    (lambda (ctx)
      (let ((ra (^local-var 'ra))
            (fs (^local-var 'fs))
            (link (^local-var 'link))
            (base (^local-var 'base))
            (frame (^local-var 'frame))
            (prev_link (^local-var 'prev_link))
            (prev_frame (^local-var 'prev_frame))
            (chain (^local-var 'chain)))
        (^ (^if (^> (gvm-state-sp-use ctx 'rd) 0)
                (univ-with-ctrlpt-attribs
                 ctx
                 #f
                 ra
                 (lambda ()

                   (^ (^var-declaration
                       'int
                       fs
                       (univ-get-ctrlpt-attrib ctx ra 'fs))

                      (^var-declaration
                       'int
                       link
                       (univ-get-ctrlpt-attrib ctx ra 'link))

                      (^var-declaration
                       'int
                       base
                       (^- (gvm-state-sp-use ctx 'rd) fs))

                      (^extensible-array-to-array!
                       (gvm-state-stack-use ctx 'rdwr)
                       (^+ (gvm-state-sp-use ctx 'rd) 1))

                      (^var-declaration
                       'frame
                       chain)

                      (^if (^> base 0)

                           (^ (^assign chain
                                       (^frame-box
                                        (^subarray
                                         (gvm-state-stack-use ctx 'rd)
                                         base
                                         (^+ fs 1))))

                              (^assign (^array-index
                                        (^frame-slots chain)
                                        (^int 0))
                                       ra)

                              (^assign (gvm-state-sp-use ctx 'wr)
                                       base)

                              (^var-declaration
                               'frame
                               prev_frame
                               (^alias chain))

                              (^var-declaration
                               'int
                               prev_link
                               link)

                              (^assign ra
                                       (^cast* 'returnpt
                                               (^array-index
                                                (^frame-slots prev_frame)
                                                prev_link)))

                              (univ-with-ctrlpt-attribs
                               ctx
                               #t
                               ra
                               (lambda ()

                                 (^ (^assign
                                     fs
                                     (univ-get-ctrlpt-attrib ctx ra 'fs))

                                    (^assign
                                     link
                                     (univ-get-ctrlpt-attrib ctx ra 'link))

                                    (^assign
                                     base
                                     (^- (gvm-state-sp-use ctx 'rd)
                                         fs))

                                    (^while (^> base 0)
                                            (^ (^var-declaration
                                                'frame
                                                frame
                                                (^frame-box
                                                 (^subarray
                                                  (gvm-state-stack-use ctx 'rd)
                                                  base
                                                  (^+ fs 1))))

                                               (^assign
                                                (^array-index
                                                 (^frame-unbox frame)
                                                 (^int 0))
                                                ra)

                                               (^assign
                                                (gvm-state-sp-use ctx 'wr)
                                                base)

                                               (^assign
                                                (^array-index
                                                 (^frame-slots prev_frame)
                                                 prev_link)
                                                (^alias frame))

                                               (^assign
                                                prev_frame
                                                (^alias frame))

                                               (^unalias frame)

                                               (^assign
                                                prev_link
                                                link)

                                               (^assign
                                                ra
                                                (^cast* 'returnpt
                                                        (^array-index
                                                         (^frame-slots prev_frame)
                                                         prev_link)))

                                               (univ-with-ctrlpt-attribs
                                                ctx
                                                #t
                                                ra
                                                (lambda ()

                                                  (^ (^assign
                                                      fs
                                                      (univ-get-ctrlpt-attrib ctx ra 'fs))

                                                     (^assign
                                                      link
                                                      (univ-get-ctrlpt-attrib ctx ra 'link))

                                                     (^assign
                                                      base
                                                      (^- (gvm-state-sp-use ctx 'rd)
                                                          fs)))))))

                                    (^assign
                                     (^array-index
                                      (gvm-state-stack-use ctx 'rd)
                                      link)
                                     (^array-index
                                      (gvm-state-stack-use ctx 'rd)
                                      (^int 0)))

                                    (^assign
                                     (^array-index
                                      (gvm-state-stack-use ctx 'rd)
                                      (^int 0))
                                     ra)

                                    (^assign
                                     (^array-index
                                      (^frame-slots prev_frame)
                                      prev_link)
                                     (^frame-box
                                      (^array-shrink-possibly-copy!
                                       (gvm-state-stack-use ctx 'rd)
                                       (^+ fs 1))))))))

                           (^ (^assign
                               (^array-index
                                (gvm-state-stack-use ctx 'rd)
                                link)
                               (^array-index
                                (gvm-state-stack-use ctx 'rd)
                                (^int 0)))

                              (^assign
                               (^array-index
                                (gvm-state-stack-use ctx 'rd)
                                (^int 0))
                               ra)

                              (^assign
                               chain
                               (^frame-box
                                (^array-shrink-possibly-copy!
                                 (gvm-state-stack-use ctx 'rd)
                                 (^+ fs 1))))))

                      (if (univ-stack-resizable? ctx)

                          (^assign
                           (gvm-state-stack-use ctx 'rd)
                           (^extensible-array-literal
                            'scmobj
                            (list chain)))

                          (^assign
                           (^array-index
                            (gvm-state-stack-use ctx 'rd)
                            (^int 0))
                           chain))

                      (^assign
                       (gvm-state-sp-use ctx 'wr)
                       0)))))

           (^return
            (^rts-jumpable-use 'underflow)))))))

   (univ-define-rtlib-feature 'underflow
    (lambda (ctx feature)
      (if (eq? 'js (target-name (ctx-target ctx)))
          (univ-use-rtlib ctx 'returnpt_init))
      (univ-jumpable-declaration-defs
       ctx
       #t
       'underflow
       'returnpt
       '()
       (list (univ-field 'id 'int (^int 0) '(inherited))
             (univ-field 'parent 'parententrypt (^null) '(inherited))
             (univ-field 'fs 'int (^int 0) '(inherited))
             (univ-field 'link 'int (^int 0) '(inherited)))
       (univ-emit-fn-body
        ctx
        "\n"
        (lambda (ctx)
          (let ((nextf (^local-var 'nextf))
                (frame (^local-var 'frame))
                (ra (^local-var 'ra))
                (fs (^local-var 'fs))
                (link (^local-var 'link)))

            (^ (^var-declaration
                'scmobj
                nextf
                (^array-index
                 (gvm-state-stack-use ctx 'rd)
                 (^int 0)))

               (^if (^eq? nextf (univ-end-of-cont-marker ctx))
                    (^return (^null))) ;; exit trampoline

               (^var-declaration
                'frm
                frame
                (^frame-unbox nextf))

               (^var-declaration
                'returnpt
                ra
                (^cast* 'returnpt
                        (^array-index frame (^int 0))))

               (univ-with-ctrlpt-attribs
                ctx
                #f
                ra
                (lambda ()

                  (^ (^var-declaration
                      'int
                      fs
                      (univ-get-ctrlpt-attrib ctx ra 'fs))

                     (^var-declaration
                      'int
                      link
                      (univ-get-ctrlpt-attrib ctx ra 'link))

                     (if (univ-stack-resizable? ctx)

                         (^assign (gvm-state-stack-use ctx 'wr)
                                  (^copy-array-to-extensible-array
                                   frame
                                   (^+ fs 1)))

                         (^move-array-to-array
                          frame
                          (^int 0)
                          (gvm-state-stack-use ctx 'rd)
                          (^int 0)
                          (^+ fs 1)))

                     (^assign (gvm-state-sp-use ctx 'wr)
                              fs)

                     (^assign (^array-index
                               (gvm-state-stack-use ctx 'rd)
                               (^int 0))
                              (^alias
                               (^array-index frame link)))

                     (^assign (^array-index
                               (gvm-state-stack-use ctx 'rd)
                               link)
                              (^rts-jumpable-use 'underflow)))))

               (^return (^upcast* 'returnpt 'jumpable ra)))))))))

  ;;---------------------------------------------------------------------------

  ;; Parameter processing and argument count checking

  (univ-define-rtlib-feature 'nargs
   (univ-rtlib-feature-field 'int
                             (lambda (ctx)
                               (^int 0))))

  (univ-define-rtlib-feature 'build_rest_from_stack
   (univ-rtlib-feature-method
    '(public)
    'bool
    (list (univ-field 'nrp 'int))
    "\n"
    '()
    (lambda (ctx)
      (let ((rest (^local-var 'rest))
            (nrp (^local-var 'nrp)))
        (^ (^var-declaration 'scmobj rest (^null-obj))
           (^if (^< (^getnargs)
                    nrp)
                (^return (^bool #f)))
           (^while (^> (^getnargs)
                       nrp)
                   (^ (^pop (lambda (expr)
                              (^assign rest
                                       (^cons expr
                                              rest))))
                      (^inc-by (gvm-state-nargs-use ctx 'rdwr)
                               -1)))
           (^push rest)
           (^return (^bool #t)))))))

  (univ-define-rtlib-feature 'build_rest
   (univ-rtlib-feature-method
    '(public)
    'bool
    (list (univ-field 'nrp 'int))
    "\n"
    '()
    (lambda (ctx)
      (let ((nrp (^local-var 'nrp))
            (ok (^local-var 'ok)))
        (^
         (^var-declaration 'bool ok (^bool #f))
         (univ-push-args ctx)
         (^assign ok (^call-prim (^rts-method-use 'build_rest_from_stack)
                                 nrp))

         (^if ok
              (^inc-by (^getnargs) (^int 1)))

         (univ-pop-args-to-regs ctx 0)
         (^return ok))))))

  (univ-define-rtlib-feature 'build_key_from_stack
   (univ-rtlib-feature-method
    '(public)
    'jumpable
    (list (univ-field 'nb_req_opt 'int)
          (univ-field 'nb_parms 'int)
          (univ-field 'key_descr '(array scmobj)))
    "\n"
    '()
    (lambda (ctx)
      (let ((nb_req_opt (^local-var 'nb_req_opt))
            (nb_parms (^local-var 'nb_parms))
            (key_descr (^local-var 'key_descr))
            (key_vals (^local-var 'key_vals))
            (nb_key_args (^local-var 'nb_key_args))
            (nb_key_parms (^local-var 'nb_key_parms))
            (i (^local-var 'i))
            (k (^local-var 'k))
            (key (^local-var 'key))
            (val (^local-var 'val)))
        (^
         (^var-declaration 'int nb_key_args (^- (^getnargs) nb_req_opt))
         (^var-declaration 'int nb_key_parms (^- nb_parms nb_req_opt))
         (^var-declaration 'int k (^int 0))
         (^var-declaration 'int i (^int 0))
         (^var-declaration 'scmobj key (^null))
         (^var-declaration 'scmobj val (^null))
         (^var-declaration '(array scmobj) key_vals (^null-obj))

         (^if (^or (^< nb_key_args (^int 0)) ;; not all required and optional arguments supplied?
                   (^!= (^parens (^bitand nb_key_args (^int 1))) (^int 0))) ;; keyword arguments must come in pairs
              (^return (^cast*-jumpable
                        (^getpeps '##raise-wrong-number-of-arguments-exception-nary))))

         (^assign key_vals (^new-array 'scmobj nb_key_parms))

         (^while (^< k nb_key_parms)
                 (^ (^assign (^array-index key_vals k)
                             (^array-index key_descr
                                           (^+ (^* k 2) (^int 1))))
                    (^inc-by k 1)))

         (^assign k (^int 0))

         (^while (^< k nb_key_args)
                 (^
                  (^assign val (univ-stk-slot-from-tos ctx k))
                  (^inc-by k 1)
                  (^assign key (univ-stk-slot-from-tos ctx k))
                  (^inc-by k 1)

                  (^if (^not (^parens (^keyword? key)))
                       (^return (^cast*-jumpable
                                 (^getpeps '##raise-keyword-expected-exception-nary))))

                  (^assign i (^int 0))
                  (^while (^< i nb_key_parms)
                          (^
                           (^if (^eq? key (^array-index key_descr (^* i 2)))
                                (^ (^assign (^array-index key_vals i) val)
                                   (^assign i (^+ nb_key_parms (^int 1)))))
                           (^inc-by i 1)))

                  (^if (^= i nb_key_parms)
                       (^return (^cast*-jumpable
                                 (^getpeps '##raise-unknown-keyword-argument-exception-nary))))))

         (^assign k (^int 0))

         ;; Pop old key args
         (^inc-by (gvm-state-sp-use ctx 'rdwr) (^- nb_key_args))

         (^while (^< k nb_key_parms)
                 (^
                  (^push (^array-index key_vals k))
                  (^inc-by k 1)))

         (^assign (^getnargs) nb_parms)

         (^return (^null)))))))

  (univ-define-rtlib-feature 'build_key
   (univ-rtlib-feature-method
    '(public)
    'jumpable
    (list (univ-field 'nb_req_opt 'int)
          (univ-field 'nb_parms 'int)
          (univ-field 'key_descr '(array scmobj)))
    "\n"
    '()
    (lambda (ctx)
      (let ((nb_req_opt (^local-var 'nb_req_opt))
            (nb_parms (^local-var 'nb_parms))
            (key_descr (^local-var 'key_descr))
            (error (^local-var 'error)))
        (^
         (^var-declaration 'jumpable error (^null))

         (univ-push-args ctx)

         (^assign error (^call-prim (^rts-method-use 'build_key_from_stack)
                                    nb_req_opt
                                    nb_parms
                                    key_descr))

         (univ-pop-args-to-regs ctx 0)

         (^return error))))))

  (univ-define-rtlib-feature 'build_key_rest
   (univ-rtlib-feature-method
    '(public)
    'jumpable
    (list (univ-field 'nb_req_opt 'int)
          (univ-field 'nb_parms 'int)
          (univ-field 'key_descr '(array scmobj)))
    "\n"
    '()
    (lambda (ctx)
      (let ((nb_req_opt (^local-var 'nb_req_opt))
            (nb_parms (^local-var 'nb_parms))
            (key_descr (^local-var 'key_descr))
            (k (^local-var 'k))
            (fnk (^local-var 'fnk))
            (rest (^local-var 'rest))
            (empty_rest (^local-var 'empty_rest))
            (error (^local-var 'error)))
        (^
         (^var-declaration 'int k (^- (^getnargs) nb_req_opt))
         (^var-declaration 'int fnk (^- k 1))
         (^var-declaration 'scmobj rest (^null))
         (^var-declaration 'bool empty_rest (^bool #t))
         (^var-declaration 'jumpable error (^null))

         (^if (^< k (^int 0)) ;; not all required and optional arguments supplied?
              (^return
               (^cast*-jumpable
                (^getpeps '##raise-wrong-number-of-arguments-exception-nary))))

         (univ-push-args ctx)

         ;; find first non-keyword pair in remaining arguments
         (^while (^and (^>= fnk 0) empty_rest)
                 (^
                  (^if (^not (^parens (^keyword? (univ-stk-slot-from-tos ctx fnk))))
                       (^assign empty_rest (^bool #f))
                       (^inc-by fnk -2))))

         (^if (^and (^not empty_rest)
                    (^not (^call-prim (^rts-method-use 'build_rest_from_stack)
                                      (^- (^getnargs) (^- fnk (^int 1))))))
              (^ (univ-pop-args-to-regs ctx 0)
                 (^return
                  (^cast*-jumpable
                   (^getpeps '##raise-wrong-number-of-arguments-exception-nary)))))

         (^if (^not empty_rest)
              (^pop (lambda (expr) (^assign rest expr))))

         (^assign error (^call-prim (^rts-method-use 'build_key_from_stack)
                                    nb_req_opt
                                    (^- nb_parms (^int 1))
                                    key_descr))

         (^if (^not (^parens (^eq? error (^null))))
              (^ ;; unbundle the rest argument
               (^while (^not (^parens (^eq? rest (^null))))
                       (^ (^push (^getcar rest))
                          (^assign rest (^getcdr rest))
                          (^inc-by (^getnargs) 1)
                          (^inc-by (gvm-state-nargs-use ctx 'rdwr) 1)))
               (univ-pop-args-to-regs ctx 0)
               (^return error)))

         (^push rest)

         (^assign (^getnargs) nb_parms)

         (univ-pop-args-to-regs ctx 0)

         (^return (^null)))))))

  (univ-define-rtlib-feature 'wrong_key_args
   (univ-rtlib-feature-method
    '(public)
    'jumpable
    (list (univ-field 'proc 'entrypt)
          (univ-field 'exception 'jumpable))
    "\n"
    '()
    (lambda (ctx)
      (let ((proc (^local-var 'proc))
            (i (^local-var 'i))
            (exception (^local-var 'exception)))
        (^ (^expr-statement
            (^call-prim (^rts-method-use-priv 'prepend_arg1) proc))
           (^return exception))))))

  (univ-define-rtlib-feature 'wrong_nargs
   (univ-rtlib-feature-method
    '(public)
    'jumpable
    (list (univ-field 'proc 'entrypt))
    "\n"
    '()
    (lambda (ctx)
      (let ((proc (^local-var 'proc))
            (i (^local-var 'i)))
        (^ (^expr-statement
            (^call-prim (^rts-method-use-priv 'prepend_arg1) proc))
           (^return
            (^upcast*
             'parententrypt
             'jumpable
             (^getpeps '##raise-wrong-number-of-arguments-exception-nary))))))))

  (univ-define-rtlib-feature 'prepend_arg1
   (univ-rtlib-feature-method
    '()
    'noresult
    (list (univ-field 'arg1 'scmobj))
    "\n"
    '()
    (lambda (ctx)
      (let ((arg1 (^local-var 'arg1))
            (i (^local-var 'i)))
        (^ (^var-declaration 'int i (^int 0))
           (univ-push-args ctx)
           (^push (^null))
           (^while (^< i (^getnargs))
                   (^ (^assign (univ-stk-slot-from-tos ctx i)
                               (univ-stk-slot-from-tos ctx (^parens (^+ i (^int 1)))))
                      (^inc-by i
                               1)))
           (^assign (univ-stk-slot-from-tos ctx i)
                    arg1)
           (^inc-by (gvm-state-nargs-use ctx 'rdwr)
                    1)
           (univ-pop-args-to-regs ctx 0))))))

  ;;---------------------------------------------------------------------------

  ;; Temporary variables

  (for-each
   (lambda (feature)
     (univ-define-rtlib-feature feature
      (univ-rtlib-feature-field 'scmobj
                                (lambda (ctx)
                                  (^null)))))
   '(temp1 temp2))

  (for-each
   (lambda (feature)
     (univ-define-rtlib-feature feature
      (univ-rtlib-feature-field 'int
                                (lambda (ctx)
                                  (^int 0)))))
   '(inttemp1 inttemp2))

  ;;---------------------------------------------------------------------------

  ;; Polling

  (univ-define-rtlib-feature 'pollcount
   (univ-rtlib-feature-field 'int
                             (lambda (ctx)
                               (^int poll-interval))))

  (univ-define-rtlib-feature 'returncount
   (univ-rtlib-feature-field 'int
                             (lambda (ctx)
                               (^int univ-return-interval))))

  (univ-define-rtlib-feature 'poll
   (univ-rtlib-feature-method
    '(public)
    'jumpable
    (list (univ-field 'dest 'ctrlpt))
    "\n"
    '()
    (lambda (ctx)
      (let ((dest (^local-var 'dest)))
        (^inc-by
         (gvm-state-pollcount-use ctx 'rdwr)
         -1
         (lambda (inc)
           (^ (^if (^<= inc (^int 0))
                   (^ (^assign (gvm-state-pollcount-use ctx 'wr)
                               poll-interval)
                      (if (and (univ-stack-resizable? ctx)
                               (not (eq? (target-name (ctx-target ctx)) 'go)) ;; TODO : find an efficient way to shrink the stack in go
                               (not (eq? (target-name (ctx-target ctx)) 'python))) ;; TODO : find an efficient way to shrink the stack in python
                          (^array-shrink! (^rts-field-use 'stack) (^+ (^rts-field-use 'sp) (^int 1)))
                          (^))))
              (^return (^upcast* 'ctrlpt 'jumpable dest)))))))))

  (univ-define-rtlib-feature 'unwind
   (univ-rtlib-feature-method
    '(public)
    'jumpable
    (list (univ-field 'dest 'ctrlpt))
    "\n"
    '()
    (lambda (ctx)
      (let ((dest (^local-var 'dest)))
        (^inc-by
         (gvm-state-pollcount-use ctx 'rdwr)
         -1
         (lambda (inc)
           (^ (^if (^<= inc (^int 0))
                   (^ (^assign (gvm-state-pollcount-use ctx 'wr)
                               unwind-interval)
                      (if (and (univ-stack-resizable? ctx)
                               (not (eq? (target-name (ctx-target ctx)) 'go)) ;; TODO : find an efficient way to shrink the stack in go
                               (not (eq? (target-name (ctx-target ctx)) 'python))) ;; TODO : find an efficient way to shrink the stack in python
                          (^array-shrink! (^rts-field-use 'stack) (^+ (^rts-field-use 'sp) (^int 1)))
                          (^))))
              (^return (^upcast* 'ctrlpt 'jumpable dest)))))))))

  ;;---------------------------------------------------------------------------

  ;; Main VM and processor structures

  (univ-define-rtlib-feature 'current_vm
   (univ-rtlib-feature-field
    'scmobj
    (lambda (ctx)
      (^structure-box
       (^array-literal
        'scmobj
        (list (^obj #f) ;; type descriptor (filled in later)
              (^obj 1)  ;; lock1
              (^obj #f) ;; unused-field2
              (^obj #f) ;; unused-field3
              (^obj #f) ;; unused-field4
              (^obj #f) ;; unused-field5
              (^obj #f) ;; unused-field6
              (^obj #f) ;; unused-field7
              (^obj #f) ;; unused-field8
              (^obj 0)  ;; lock2
              (^obj #f) ;; unused-field10
              (^obj #f) ;; unused-field11
              (^obj #f) ;; unused-field12
              (^obj #f) ;; unused-field13
              (^obj #f) ;; unused-field14
              (^obj #f) ;; unused-field15
              (^obj #f) ;; unused-field16
              (^obj #f) ;; processor-deq-next
              (^obj #f) ;; processor-deq-prev
              (^obj #f) ;; idle-processor-count
              ))))))

  (univ-define-rtlib-feature 'current_processor
   (univ-rtlib-feature-field
    'scmobj
    (lambda (ctx)
      (^structure-box
       (^array-literal
        'scmobj
        (list (^obj #f) ;; type descriptor (filled in later)
              (^obj 1)  ;; lock1
              (^obj #f) ;; condvar-deq-next
              (^obj #f) ;; condvar-deq-prev
              (^obj #f) ;; btq-color
              (^obj #f) ;; btq-parent
              (^obj #f) ;; btq-left
              (^obj #f) ;; btq-leftmost
              (^obj #f) ;; false
              (^obj 0)  ;; lock2
              (^obj #f) ;; toq-color
              (^obj #f) ;; toq-parent
              (^obj #f) ;; toq-left
              (^obj #f) ;; toq-leftmost
              (^structure-box  ;; current-thread
               (^array-literal
                'scmobj
                (list (^obj #f)  ;; type descriptor (filled in later)
                      (^obj #f)  ;; lock1
                      (^obj #f)  ;; btq-deq-next
                      (^obj #f)  ;; btq-deq-prev
                      (^obj #f)  ;; btq-color
                      (^obj #f)  ;; btq-parent
                      (^obj #f)  ;; btq-left
                      (^obj #f)  ;; btq-leftmost
                      (^obj #f)  ;; tgroup
                      (^obj #f)  ;; lock2
                      (^obj #f)  ;; toq-color
                      (^obj #f)  ;; toq-parent
                      (^obj #f)  ;; toq-left
                      (^obj #f)  ;; toq-leftmost
                      (^obj #f)  ;; threads-deq-next
                      (^obj #f)  ;; threads-deq-prev
                      (^obj #f)  ;; floats
                      (^obj #f)  ;; btq-container
                      (^obj #f)  ;; toq-container
                      (^obj #f)  ;; name
                      (^obj #f)  ;; end-condvar
                      (^obj #f)  ;; exception?
                      (^obj #f)  ;; result
                      (^obj #f)  ;; cont
                      (^vector-box ;; denv
                       (^array-literal
                        'scmobj
                        (list (^vector-box
                               (^array-literal
                                'scmobj
                                (list (^obj #f)
                                      (^obj '())
                                      (^obj '()))))
                              (^obj #f)
                              (^obj #f)
                              (^obj #f)
                              (^obj #f)
                              (^obj #f)
                              (^obj #f)
                              (^obj #f))))
                      (^obj #f)  ;; denv-cache1
                      (^obj #f)  ;; denv-cache2
                      (^obj #f)  ;; denv-cache3
                      (^obj #f)  ;; repl-channel
                      (^obj #f)  ;; mailbox
                      (^obj #f)  ;; specific
                      (^obj #f)  ;; resume-thunk
                      (^obj #f)  ;; interrupts-head
                      (^obj #f)  ;; interrupts-tail
                      (^obj #f)  ;; last-processor
                      ;;(^obj #f) ;; pinned
                      )))
              (^obj #f) ;; unused-field15
              (^obj #f) ;; floats
              (^obj #f) ;; processor-deq-next
              (^obj #f) ;; processor-deq-prev
              (^obj #f) ;; id
              (^obj #f) ;; interrupts-head
              (^obj #f) ;; interrupts-tail
              ))))))

  ;;---------------------------------------------------------------------------

  ;; Module registry

  (univ-define-rtlib-feature 'modlinkinfo
   (univ-rtlib-feature-class
    '() ;; properties
    #f ;; extends
    '() ;; class-fields
    (list (univ-field 'name 'str #f '(public)) ;; instance-fields
          (univ-field 'index 'int #f '(public))
          (univ-field 'preload 'int #f '(public)))))

  (univ-define-rtlib-feature 'module_map
   (univ-rtlib-feature-field-priv '(dict str modlinkinfo)
                                  (lambda (ctx)
                                    (^empty-dict '(dict str modlinkinfo)))))

  (univ-define-rtlib-feature 'module_count
   (univ-rtlib-feature-field-priv 'int
                                  (lambda (ctx)
                                    (^int 0))))

  (univ-define-rtlib-feature 'module_table
   (univ-rtlib-feature-field-priv '(array scmobj)
                                  (lambda (ctx)
                                    (^null))))

  (univ-define-rtlib-feature 'module_latest_registered
   (univ-rtlib-feature-field-priv 'scmobj
                                  (lambda (ctx)
                                    (^null))))

  (univ-define-rtlib-feature 'module_registry_init
   (univ-rtlib-feature-method
    '()
    'noresult
    (list (univ-field 'link_info '(array modlinkinfo)))
    "\n"
    '()
    (lambda (ctx)
      (let ((link_info (^local-var 'link_info))
            (n (^local-var 'n))
            (i (^local-var 'i))
            (info (^local-var 'info)))

        (^ (^var-declaration
            'int
            n
            (^array-length link_info))

           (^var-declaration
            'int
            i
            (^int 0))

           (^assign (^rts-field-use-priv 'module_table)
                    (^new-array 'scmobj n))

           (^while (^< i n)

                   (^ (^var-declaration
                       'modlinkinfo
                       info
                       (^array-index link_info i))

                      (^dict-set 'modlinkinfo
                                 (^rts-field-use-priv 'module_map)
                                 (^field 'name info)
                                 info)

                      (^assign (^array-index (^rts-field-use-priv 'module_table) i)
                               (^null))

                      (^inc-by i 1))))))))

  (univ-define-rtlib-feature 'module_register
   (univ-rtlib-feature-method
    '(public)
    'noresult
    (list (univ-field 'module_descr 'scmobj))
    "\n"
    '()
    (lambda (ctx)
      (let ((module_descr (^local-var 'module_descr))
            (temp (^local-var 'temp))
            (name (^local-var 'name))
            (info (^local-var 'info))
            (index (^local-var 'index))
            (old (^local-var 'old)))

        (^ (^var-declaration
            'scmobj
            temp
            (^vector-ref module_descr (^int 0)))

           (^var-declaration
            'str
            name
            (^symbol-unbox
             (^vector-ref
              temp
              (^- (^vector-length temp) (^int 1)))))

           (^var-declaration
            'modlinkinfo
            info
            (^dict-get-or-null 'modlinkinfo
                               (^rts-field-use-priv 'module_map)
                               name))

           (^assign (^rts-field-use-priv 'module_latest_registered)
                    module_descr)

           (^if (^not
                 (^parens
                  (^or (^null? info)
                       (^= (^rts-field-use-priv 'module_count)
                           (^array-length (^rts-field-use-priv 'module_table))))))

                (^ (^var-declaration
                    'int
                    index
                    (^field 'index info))

                   (^var-declaration
                    'scmobj
                    old
                    (^array-index (^rts-field-use-priv 'module_table) index))

                   (^vector-set! module_descr (^int 3) (^field 'preload info))

                   (^assign (^array-index (^rts-field-use-priv 'module_table)
                                          index)
                            module_descr)

                   (^if (^null? old)

                        (^ (^inc-by (^rts-field-use-priv 'module_count)
                                    1)

                           (^if (^= (^rts-field-use-priv 'module_count)
                                    (^array-length (^rts-field-use-priv 'module_table)))
                                (^expr-statement
                                 (^call-prim (^rts-method-use 'all_modules_registered)))))))))))))

  (univ-define-rtlib-feature 'all_modules_registered
   (univ-rtlib-feature-method
    '(public)
    'noresult
    '()
    "\n"
    '()
    (lambda (ctx)
      (^expr-statement
       (^call-prim (^rts-method-use 'program_start))))))

  (univ-define-rtlib-feature 'program_started
   (univ-rtlib-feature-field-priv 'bool
                                  (lambda (ctx)
                                    (^bool #f))))

  (univ-define-rtlib-feature 'program_start
   (univ-rtlib-feature-method
    '(public)
    'noresult
    '()
    "\n"
    '()
    (lambda (ctx)
      (let ((temp (^local-var 'temp)))
        (^ (^if (^not (^rts-field-use-priv 'program_started))
                (^ (^var-declaration
                    'scmobj
                    temp
                    (^vector-ref
                     (^array-index
                      (^rts-field-use-priv 'module_table)
                      (^- (^array-length (^rts-field-use-priv 'module_table))
                          (^int 1)))
                     (^int 0)))

                   (^assign (^rts-field-use-priv 'program_started)
                            (^bool #t))

                   (^setglo '##vm-main-module-ref
                            (^vector-ref
                             temp
                             (^- (^vector-length temp)
                                 (^int 1))))

                   (^setglo '##program-descr
                            (^vector-box
                             (^array-literal
                              'scmobj
                              (list (^vector-box
                                     (^rts-field-use-priv 'module_table))
                                    (^obj '())
                                    (^obj #f)))))

                   ;; execute first module

                   (^assign (gvm-state-sp-use ctx 'wr)
                            (^int -1))

                   (^push (univ-end-of-cont-marker ctx))

                   (^expr-statement
                    (^call-prim (^rts-method-use 'call_start)
                                (^vector-ref
                                 (^array-index
                                  (^rts-field-use-priv 'module_table)
                                  (^int 0))
                                 (^int 4))
                                (^array-literal 'scmobj '())
                                (^rts-jumpable-use 'underflow))))))))))

  (univ-define-rtlib-feature 'call_start
   (univ-rtlib-feature-method
    '(public)
    'noresult
    (list (univ-field 'proc 'scmobj)
          (univ-field 'args '(array scmobj))
          (univ-field 'ra 'scmobj))
    "\n"
    '()
    (lambda (ctx)
      (let ((proc (^local-var 'proc))
            (args (^local-var 'args))
            (ra (^local-var 'ra)))
        (^ (^assign (^getreg 0) ra)
           (^expr-statement
            (^call-prim (^rts-method-use 'push_args)
                        args))
           (^expr-statement
            (^call-prim (^rts-method-use 'trampoline)
                        (^downupcast* 'entrypt 'jumpable proc))))))))

  (univ-define-rtlib-feature 'push_args
   (univ-rtlib-feature-method
    '(public)
    'noresult
    (list (univ-field 'args '(array scmobj)))
    "\n"
    '()
    (lambda (ctx)
      (let ((args (^local-var 'args))
            (i (^local-var 'i)))
        (^
         (^var-declaration 'int i (^int 0))
         (^assign (^getnargs) (^array-length args))
         (^while (^< i (^getnargs))
                 (^ (^push
                     (^array-index args i))
                    (^inc-by i 1)))
         (univ-pop-args-to-regs ctx 0))))))

  ;;---------------------------------------------------------------------------

  ;; Trampoline

  (univ-define-rtlib-feature 'trampoline
   (univ-rtlib-feature-method
    '(public)
    'noresult
    (list (univ-field 'pc 'jumpable))
    "\n"
    '()
    (lambda (ctx)
      (let ((pc (^local-var 'pc)))
        (^while (^!= pc (^null)) ;; exit trampoline?
                (^assign pc
                         (^jump pc)))))))

  ;;---------------------------------------------------------------------------

  ;; Conversions between Scheme and host

  (univ-define-rtlib-feature 'foreign2host
   (univ-rtlib-feature-method
    '(public)
    'object
    (list (univ-field 'obj 'scmobj))
    "\n"
    '()
    (lambda (ctx)
      (let ((obj (^local-var 'obj)))
        (^return (^field 'val obj))))))

  (univ-define-rtlib-feature 'host2foreign
   (univ-rtlib-feature-method
    '(public)
    'object
    (list (univ-field 'val 'object))
    "\n"
    '()
    (lambda (ctx)
      (let ((val (^local-var 'val)))
        (^return (^new-foreign val (^obj #f)))))))

  (univ-define-rtlib-feature 'scheme2scm
   (univ-rtlib-feature-method
    '(public)
    'scmobj
    (list (univ-field 'obj 'scmobj))
    "\n"
    '()
    (lambda (ctx)
      (let ((obj (^local-var 'obj)))
        (^return (^field 'scmobj obj))))))

  (univ-define-rtlib-feature 'scm2scheme
   (univ-rtlib-feature-method
    '(public)
    'scmobj
    (list (univ-field 'scmobj 'scmobj))
    "\n"
    '()
    (lambda (ctx)
      (let ((scmobj (^local-var 'scmobj)))
        (^return (^new-scheme scmobj))))))

  (univ-define-rtlib-feature 'function2scm
   (univ-rtlib-feature-method
    '(public)
    'object
    (list (univ-field 'obj 'object))
    "\n"
    '()
    (lambda (ctx)
      (let ((obj (^local-var 'obj))
            (proc 'proc))
        (^ (^procedure-declaration
            #f
            'entrypt
            proc
            '()
            "\n"
            (univ-rename-fields
             ctx
             (list (univ-field 'id 'int (^int 0) '()) ;; attributes
                   (univ-field 'parent 'parententrypt (^null) '())
                   (univ-field 'nfree 'int (^int -1) '())
                   (univ-field 'name 'symbol (^obj #f) '())
                   (univ-field 'ctrlpts '(array ctrlpt) (^null) '())
                   (univ-field 'info 'scmobj (^obj #f) '())
                   (univ-field 'prim 'bool (^obj #f) '())))
            (^return-call-prim                        ;; body
             (^rts-method-ref 'scm2host_call)
             obj))

           (^assign (^field 'parent (^prefix proc)) (^prefix proc))
           (^assign (^field 'ctrlpts (^prefix proc))
                    (^array-literal '(array ctrlpt) (list (^prefix proc))))
           (^return (^prefix proc)))))))

  (univ-define-rtlib-feature 'host2scm
   (univ-rtlib-feature-method
    '(public)
    'scmobj
    (list (univ-field 'obj 'object))
    "\n"
    '()
    (lambda (ctx)
      (let ((obj (^local-var 'obj))
            (alist (^local-var 'alist))
            (key (^local-var 'key)))

        (define (try-convert-array ctx obj type)
          (let ((constructor (univ-array-constructor ctx type)))
            (if (or (not constructor)
                    (and (not (eq? type 'scmobj)) ;; avoid useless tests
                         (equal? constructor
                                 (univ-array-constructor ctx 'scmobj))))
                (^)
                (^if (^instanceof constructor obj)
                     (^return
                      (^vect-box type
                                 (if (eq? type 'scmobj)
                                     (^map (^rts-method-use 'host2scm) obj)
                                     obj)))))))

        (^
         (^if (^void? obj)
              (^return (^void-obj)))

         (case (target-name (ctx-target ctx))
           ((js)
            (^if (^null? obj)
                 (^return (^absent))))
           (else
            (^)))

         (case (target-name (ctx-target ctx))
           ((php)
            (^))
           (else
            (^if (^function? obj)
                 (^return-call-prim
                  (^rts-method-use 'function2scm)
                  obj))))

         (^if (^bool? obj)
              (^return (^boolean-box obj)))

         (case (target-name (ctx-target ctx))
           ((js)
            (^ (^if (univ-emit-js-number? ctx obj)
                    (^if (^and (^= (^parens (^bitior obj 0)) obj)
                               (^and (^>= obj -536870912)
                                     (^<= obj 536870911)))
                         (^return (^fixnum-box obj))
                         (^return (^flonum-box obj))))
               (^if (univ-emit-js-bigint? ctx obj)
                    (^if (^and (^>= obj -536870912)
                               (^<= obj 536870911))
                         (^return (^fixnum-box
                                   (^ (^type 'number) (^parens obj))))
                         (^return-call-prim
                          (^rts-method-use 'bignum_from_bigint)
                          obj)))))
           ((python)
            (^ (^if (^ "isinstance(" obj ", numbers.Integral)")
                    (^if (^and (^>= obj -536870912)
                               (^<= obj 536870911))
                         (^return (^fixnum-box (^ (^type 'int) (^parens obj))))
                         (^return-call-prim
                          (^rts-method-use 'bignum_from_bigint)
                          obj)))
               (^if (^float? obj)
                    (^return (^flonum-box obj)))))
           (else
            (^ (^if (^and (^int? obj)
                          (^and (^>= obj -536870912)
                                (^<= obj 536870911)))
                    (^return (^fixnum-box obj)))
               (^if (^float? obj)
                    (^return (^flonum-box obj))))))

         (^if (^str? obj)
              (^return (^str->string obj)))

         (try-convert-array ctx obj 'scmobj)
         (try-convert-array ctx obj 'u8)
         (try-convert-array ctx obj 'u16)
         (try-convert-array ctx obj 'u32)
         (try-convert-array ctx obj 'u64)
         (try-convert-array ctx obj 's8)
         (try-convert-array ctx obj 's16)
         (try-convert-array ctx obj 's32)
         (try-convert-array ctx obj 's64)
         (try-convert-array ctx obj 'f32)
         (try-convert-array ctx obj 'f64)

         ;; "scheme" objects need to be unboxed
         (^if (^scheme? obj)
              (^return-call-prim
               (^rts-method-use 'scheme2scm)
               obj))

         ;; foreign objects just pass through
         (^if (^foreign? obj)
              (^return obj))

         ;; all other host objects are boxed into a foreign object
         (^return-call-prim
          (^rts-method-use 'host2foreign)
          obj))))))

  (univ-define-rtlib-feature 'scm_call
   (univ-rtlib-feature-method
    '(public)
    'object
    (list (univ-field 'proc 'scmobj)
          (univ-field 'args '(array scmobj)))
    "\n"
    '()
    (lambda (ctx)
      (let ((args (^local-var 'args))
            (proc (^local-var 'proc)))
        (^ (^assign (gvm-state-sp-use ctx 'wr) -1)
           (^push (univ-end-of-cont-marker ctx))
           (^expr-statement
            (^call-prim (^rts-method-use 'call_start)
                        proc
                        args
                        (^rts-jumpable-use 'underflow)))
           ;; TODO: fix issue that there is no guarantee that the Scheme
           ;; call to "proc" has terminated when call_start returns.
           (^return (^getreg 1)))))))

  (univ-define-rtlib-feature 'host2scm_call
   (univ-rtlib-feature-method
    '(public)
    'object
    (list (univ-field 'proc 'scmobj)
          (univ-field 'args '(array scmobj)))
    "\n"
    '()
    (lambda (ctx)
      (let ((args (^local-var 'args))
            (proc (^local-var 'proc)))
        (^return
         (^call-prim (^rts-method-use 'scm2host)
                     (^call-prim (^rts-method-use 'scm_call)
                                 proc
                                 (^map (^rts-method-use 'host2scm)
                                       args))))))))

  (univ-define-rtlib-feature 'procedure2host
   (univ-rtlib-feature-method
    '(public)
    'object
    (list (univ-field 'obj 'scmobj))
    "\n"
    '()
    (lambda (ctx)
      (let ((obj (^local-var 'obj))
            (args (^local-var 'args))
            (fn (^local-var 'fn)))
        (^
         (univ-emit-function-declaration
          ctx
          #f  ;; not global
          fn  ;; name
          'object  ;; result type
          (case (target-name (ctx-target ctx))  ;; parameter list
            ((js php) '())
            ((python ruby) (list (univ-field '*args '()))))
          (^) ;; attributes
          (univ-emit-fn-body
           ctx
           "\n"
           (lambda (ctx)
             (^ (case (target-name (ctx-target ctx)) ;; body
                  ((js)
                   (^var-declaration
                    '()
                    args
                    (^call-prim (^member (^member (^member "Array" 'prototype)
                                                  'slice) 'call)
                                (^local-var 'arguments))))
                  ((php)
                   (^var-declaration
                    '()
                    args
                    (^call-prim 'func_get_args)))
                  (else
                   (^)))
                (^return
                 (^call-prim (^rts-method-ref 'host2scm_call)
                             obj
                             args)))))
          #f   ;; modifier
          #t)  ;; primitive

         (^return fn))))))

  (univ-define-rtlib-feature 'scm2host
   (univ-rtlib-feature-method
    '(public)
    'object
    (list (univ-field 'obj 'scmobj))
    "\n"
    '()
    (lambda (ctx)
      (let ((obj (^local-var 'obj)))

        (define (try-convert-array ctx obj type)
          (let ((constructor (univ-array-constructor ctx type)))
            (if (and constructor
                     (and (not (eq? type 'scmobj))
                          (equal? constructor
                                  (univ-array-constructor ctx 'scmobj))))
                (^)
                (^if (^vect? type obj)
                     (^return
                      (if (eq? type 'scmobj)
                          (^map (^rts-method-use 'scm2host)
                                (^vect-unbox type obj))
                          (^vect-unbox type obj)))))))

        (^
         (^if (^void-obj? obj)
              (^return (^void)))

         (case (target-name (ctx-target ctx))
           ((js)
            (^if (^eq? obj (^absent))
                 (^return (^null))))
           (else
            (^)))

         (case (target-name (ctx-target ctx))
           ((php) (^))
           (else
            (^if (^procedure? obj)
                 (^return-call-prim
                  (^rts-method-use 'procedure2host)
                  obj))))

         (^if (^boolean? obj)
              (^return (^boolean-unbox obj)))

         (if (and (eq? (target-name (ctx-target ctx)) 'js)
                  (eq? (univ-flonum-representation ctx) 'host)
                  (eq? (univ-fixnum-representation ctx) 'host))
             (^if  (^int? obj)
                   (^if (^and (^>= obj -536870912)
                              (^<= obj 536870911))
                        (^return (^fixnum-unbox obj))
                        (^return (^flonum-unbox obj))))
             (^
              (^if (^fixnum? obj)
                   (^return (^fixnum-unbox obj)))
              (^if (^flonum? obj)
                   (^return (^flonum-unbox obj)))))

         (^if (^bignum? obj)
              (case (target-name (ctx-target ctx))
                ((js)
                 (^return
                  (^ (^type 'number)
                     (^parens (^call-prim
                               (^rts-method-use 'bignum_to_bigint)
                               obj)))))
                (else
                 (^return-call-prim
                  (^rts-method-use 'bignum_to_bigint)
                  obj))))

         (^if (^ratnum? obj)
              (^return
               (^/ (^call-prim
                    (^rts-method-use 'scm2host)
                    (^field 'num (^cast* 'ratnum obj)))
                   (^call-prim
                    (^rts-method-use 'scm2host)
                    (^field 'den (^cast* 'ratnum obj))))))

         (^if (^string? obj)
              (case (univ-string-representation ctx)
                ((class)
                 (^return (^string->str obj)))
                ((host)
                 (^return obj))))

         (^if (^symbol? obj)
              (^return (^symbol-unbox obj)))

         (^if (^keyword? obj)
              (^return (^keyword-unbox obj)))

         (^if (^char? obj)
              (^return (^char-unbox obj)))

         (try-convert-array ctx obj 'scmobj)
         (try-convert-array ctx obj 'u8)
         (try-convert-array ctx obj 'u16)
         (try-convert-array ctx obj 'u32)
         (try-convert-array ctx obj 'u64)
         (try-convert-array ctx obj 's8)
         (try-convert-array ctx obj 's16)
         (try-convert-array ctx obj 's32)
         (try-convert-array ctx obj 's64)
         (try-convert-array ctx obj 'f32)
         (try-convert-array ctx obj 'f64)

         ;; convert list to array

         (^if (^null-obj? obj)
              (^return (^array-literal 'scmobj '())))

         (^if (^pair? obj)
              (let ((n (^local-var 'n))
                    (probe (^local-var 'probe))
                    (result (^local-var 'result)))
                (^
                 (^var-declaration 'int n (^int 0))
                 (^var-declaration 'scmobj probe obj)
                 (^while (^pair? probe)
                         (^ (^assign probe (^getcdr probe))
                            (^inc-by n 1)))
                 (^if (^not (^parens (^null-obj? probe)))
                      (^inc-by n 1))
                 (^make-array
                  'scmobj
                  (lambda (arr)
                    (^
                     (^var-declaration '(array scmobj) result arr)
                     (^assign n (^int 0))
                     (^assign probe obj)
                     (^while (^pair? probe)
                             (^ (^assign (^array-index result n)
                                         (^call-prim
                                          (^rts-method-use 'scm2host)
                                          (^getcar probe)))
                                (^assign probe (^getcdr probe))
                                (^inc-by n 1)))
                     (^if (^not (^parens (^null-obj? probe)))
                          (^assign (^array-index result n)
                                   (^call-prim
                                    (^rts-method-use 'scm2host)
                                    probe)))
                     (^return result)))
                  n
                  (^null)))))

         (case (target-name (ctx-target ctx))
           ((js) ;; TODO: cleanup
            ;; convert table to Object
            (^if (^and (^structure? obj)
                       (^eq?
                        (^array-index
                         (^field
                          'slots
                          (^array-index
                           (^field 'slots obj)
                           (^int 0)))
                         (^int 1))
                        (^obj (string->symbol "##type-5-A7AB629D-EAB0-422F-8005-08B2282E04FC"))))
                 (^ "var result = Object();"
                    (^array-index
                     (^field 'slots obj)
                     (^int 4))
                    ".forEach(function (val, key) {
                        result[key] = "
                    (^call-prim
                     (^rts-method-use 'scm2host)
                     (^local-var 'val))
                    ";
                      });"
                    "return result;")))
           (else
            (^)))

         ;; foreign objects need to be unboxed
         (^if (^foreign? obj)
              (^return-call-prim
               (^rts-method-use 'foreign2host)
               obj))

         ;; "scheme" objects just pass through
         (^if (^scheme? obj)
              (^return obj))

         ;; all other Scheme objects are boxed into a "scheme" object
         (^return-call-prim
          (^rts-method-use 'scm2scheme)
          obj))))))

  (univ-define-rtlib-feature 'scm2host_call
   (univ-rtlib-feature-method
    '(public)
    'jumpable
    (list (univ-field 'fn 'object))
    "\n"
    '()
    (lambda (ctx)
      (let ((args (^local-var 'args))
            (ra (^local-var 'ra))
            (frame (^local-var 'frame))
            (tmp (^local-var 'tmp))
            (fn (^local-var 'fn))
            (caught_exc (^local-var 'caught_exc))
            (exc (^local-var 'exc)))
        (^
         (univ-push-args ctx)
         (^var-declaration '(array scmobj)
                           args
                           (^extensible-subarray
                            (gvm-state-stack-use ctx 'rd)
                            (^- (^+ (gvm-state-sp-use ctx 'rd) 1)
                                (^getnargs))
                            (^getnargs)))
         (^inc-by (gvm-state-sp-use ctx 'rdwr) (^- (^getnargs)))
         (^var-declaration 'returnpt
                           ra
                           (^call-prim
                            (^rts-method-use 'heapify_cont)
                            (^getreg 0)))
         (^var-declaration 'frame
                           frame
                           (^array-index (gvm-state-stack-use ctx 'rd) 0))
         ;; TODO choose appropriate type for Java
         (^var-declaration '() ;??? '(array ???) <- This one is problematic.
                           tmp
                           (^map (^rts-method-use 'scm2host)
                                 args))
         (^var-declaration 'object caught_exc (^null))
         (^try-catch
          (^ (^assign tmp (^call-with-arg-array fn tmp))
             (^setreg 1
                      (^call-prim (^rts-method-use 'host2scm)
                                  tmp)))
          exc
          (^ (^assign caught_exc exc)
             (^setreg 1
                      (^call-prim (^rts-method-use 'host2scm)
                                  (^tostr caught_exc)))))
         (^assign (gvm-state-sp-use ctx 'wr) -1)
         (^inc-by (gvm-state-sp-use ctx 'rdwr)
                  1
                  (lambda (x)
                    (^assign (^array-index (gvm-state-stack-use ctx 'wr) x)
                             frame)))
         (^setreg 0 ra)
         (^setnargs 1)
         (^if (^eq? caught_exc (^null))
              (^return (^getglo '##scm2host-call-return))
              (^return (^getglo '##scm2host-call-error))))))))

  ;;---------------------------------------------------------------------------

  ;; Type constructors and predicates

  (let ()

    (define (test-instanceof ctx class)
      (^if-instanceof (^type class)
                      (^local-var 'obj)
                      (^return (^bool #t))
                      (^return (^bool #f))))

    (univ-define-rtlib-feature 'jsnumberp
      (univ-rtlib-feature-method
       '(public)
       'bool
       (list (univ-field 'obj 'object))
       "\n"
       '()
       (lambda (ctx)
         (^return
          (univ-emit-js-number?-inline ctx (^local-var 'obj))))))

    (univ-define-rtlib-feature 'flonumbox
      (univ-rtlib-feature-method
       '(public)
       'scmobj
       (list (univ-field 'val 'f64))
       "\n"
       '()
       (lambda (ctx)
         (^return
          (univ-emit-flonum-box-inline ctx (^local-var 'val))))))

    (univ-define-rtlib-feature 'flonump
      (univ-rtlib-feature-method
       '(public)
       'bool
       (list (univ-field 'obj 'scmobj))
       "\n"
       '()
       (lambda (ctx)
         (if (eq? 'go (target-name (ctx-target ctx)))
             (test-instanceof
              ctx
              'flonum)
             (^return
              (univ-emit-flonum?-inline ctx (^local-var 'obj)))))))

    (univ-define-rtlib-feature 'cons
      (univ-rtlib-feature-method
       '(public)
       'scmobj
       (list (univ-field 'car 'scmobj)
             (univ-field 'cdr 'scmobj))
       "\n"
       '()
       (lambda (ctx)
         (^return
          (univ-emit-cons-inline ctx (^local-var 'car) (^local-var 'cdr))))))

    (univ-define-rtlib-feature 'pairp
      (univ-rtlib-feature-method
       '(public)
       'bool
       (list (univ-field 'obj 'scmobj))
       "\n"
       '()
       (lambda (ctx)
         (if (eq? 'go (target-name (ctx-target ctx)))
             (test-instanceof
              ctx
              'pair)
             (^return
              (univ-emit-pair?-inline ctx (^local-var 'obj)))))))

    (univ-define-rtlib-feature 'vectorp
      (univ-rtlib-feature-method
       '(public)
       'bool
       (list (univ-field 'obj 'scmobj))
       "\n"
       '()
       (lambda (ctx)
         (if (eq? 'go (target-name (ctx-target ctx)))
             (test-instanceof
              ctx
              (if (eq? (univ-vector-representation ctx 'scmobj) 'class)
                  'vector
                  '(array scmobj)))
             (^return
              (univ-emit-vector?-inline ctx (^local-var 'obj)))))))

    (univ-define-rtlib-feature 'stringp
      (univ-rtlib-feature-method
       '(public)
       'bool
       (list (univ-field 'obj 'scmobj))
       "\n"
       '()
       (lambda (ctx)
         (if (eq? 'go (target-name (ctx-target ctx)))
             (test-instanceof
              ctx
              (if (eq? (univ-string-representation ctx) 'class)
                  'string
                  '(array unicode)))
             (^return
              (univ-emit-string?-inline ctx (^local-var 'obj)))))))

    (univ-define-rtlib-feature 'procedurep
      (univ-rtlib-feature-method
       '(public)
       'bool
       (list (univ-field 'obj 'scmobj))
       "\n"
       '()
       (lambda (ctx)
         (if (eq? 'go (target-name (ctx-target ctx)))
             (test-instanceof
              ctx
              'entrypt)
             (compiler-internal-error
              "only available on go target")))))

    (univ-define-rtlib-feature 'returnp
      (univ-rtlib-feature-method
       '(public)
       'bool
       (list (univ-field 'obj 'scmobj))
       "\n"
       '()
       (lambda (ctx)
         (if (eq? 'go (target-name (ctx-target ctx)))
             (test-instanceof
              ctx
              'returnpt)
             (compiler-internal-error
              "only available on go target"))))))

  ;;---------------------------------------------------------------------------

  ;; Base 92 decoding of 32 bit unsigned integer arrays.

  (univ-define-rtlib-feature 'base92_decode
   (univ-rtlib-feature-method
    '(public)
    'bool
    (list (univ-field 's 'str))
    "\n"
    '()
    (lambda (ctx)
      (let ((s (^local-var 's))
            (leng (^local-var 'leng))
            (i (^local-var 'i))
            (j (^local-var 'j))
            (result (^local-var 'result))
            (x (^local-var 'x))
            (r (^local-var 'r))
            (b2 (^local-var 'b2))
            (b3 (^local-var 'b3))
            (b4 (^local-var 'b4))
            (b5 (^local-var 'b5))
            (b6 (^local-var 'b6)))

        ;; For an explanation of the encoding see the procedure
        ;; base92-encode in _utils.scm.

        (define lo1   0) ;; 0..63 takes 1 byte
        (define hi1  63)
        (define lo2  64) ;; 64..82 takes 2 bytes
        (define hi2  82)
        (define lo3  83) ;; 83..90 takes 3 bytes
        (define hi3  90)
        (define lo6  91) ;; 91 takes 6 bytes
        (define base 92)

        (define (get-next-code var)
          (define backslash 92) ;; (char->integer #\\)
          (define encoding0 35) ;; (char->integer #\#) encoding of 0
          (^ (^var-declaration 'int var (^str-index-code s i))
             (^inc-by var (- encoding0))
             (^if (^< var (^int 0))
                  (^assign var (^int (- backslash encoding0))))
             (^inc-by i 1)))

        (define (add-to-result-array expr)
          (^array-push! result expr))

        (^
         (^var-declaration 'int leng (^str-length s))
         (^var-declaration 'int i (^int 0))
         (^var-declaration 'object result (^array-literal 'object '()))
         (^while
          (^< i leng)
          (^ (get-next-code x)
             (^if (^< x (^int lo2))
                  (add-to-result-array x)
                  (^ (get-next-code b2)
                     (^if (^< x (^int lo6))

                          (^ (^var-declaration 'int j (^int 0))
                             (^var-declaration 'int r (^int 0))
                             (^if (^< x (^int lo3))
                                  (^ (^assign x
                                              (^+
                                               (^* (^int base) x)
                                               (^- b2
                                                   (^int
                                                    (- (* base lo2)
                                                       lo2)))))
                                     (^if (^< x (^int 256))
                                          (add-to-result-array x)
                                          (^ (^assign
                                              j
                                              (^- (^array-length result)
                                                  (^int 1)))
                                             (^assign
                                              r
                                              (^- x (^int 255))))))
                                  (^ (get-next-code b3)
                                     (^assign x
                                              (^+
                                               (^*
                                                (^int base)
                                                (^parens
                                                 (^+
                                                  (^* (^int base) x)
                                                  b2)))
                                               (^- b3
                                                   (^int
                                                    (- (* base base lo3)
                                                       256)))))
                                     (^if (^< x (^int 65536))
                                          (add-to-result-array x)
                                          (^ (^assign
                                              j
                                              (^- (^array-length result)
                                                  (^int 2)))
                                             (^assign
                                              r
                                              (^* (^int 2)
                                                  (^parens
                                                   (^- x (^int 65535)))))))))
                             (^while
                              (^> r (^int 0))
                              (^ (add-to-result-array (^array-index result j))
                                 (^inc-by j 1)
                                 (^inc-by r -1))))

                          (^ (get-next-code b3)
                             (get-next-code b4)
                             (get-next-code b5)
                             (get-next-code b6)
                             (add-to-result-array
                              (^+
                               (^*
                                (^int base)
                                (^parens
                                 (^+
                                  (^*
                                   (^int base)
                                   (^parens
                                    (^+
                                     (^*
                                      (^int base)
                                      (^parens
                                       (^+ (^* (^int base) b2) b3)))
                                     b4)))
                                  b5)))
                               (^+ b6 65536)))))))))
         (^return result))))))

  ;;---------------------------------------------------------------------------

  (univ-define-rtlib-feature 'symbol
   (univ-rtlib-feature-class
    '() ;; properties
    'scmobj ;; extends
    '() ;; class-fields
    (list (univ-field 'hname 'str #f '(public)) ;; instance-fields
          (univ-field 'name 'scmobj #f '(public))
          (univ-field 'hash 'scmobj #f '(public))
          (univ-field 'interned 'scmobj #f '(public)))
    '() ;; class-methods
    (lambda (ctx) ;; instance-methods
      (list
       (univ-method
        (univ-tostr-method-name ctx)
        '(public)
        'str
        '()
        '()
        (univ-emit-fn-body
         ctx
         "\n"
         (lambda (ctx)
           (^return (^field 'hname (^this)))))
        (^type 'symbol))))))

  (univ-define-rtlib-feature 'structure_instance_of
   (univ-rtlib-feature-method
    '(public)
    'bool
    (list (univ-field 'obj 'scmobj)
          (univ-field 'id 'scmobj))
    "\n"
    '()
    (lambda (ctx)
      (let ((obj (^local-var 'obj))
            (id (^local-var 'id)))
        (^ (^if (^structure? obj)
                (^ (^assign obj (^structure-ref obj 0)) ;; type of the object
                   (^while (^structure? obj)
                           (^if (^eq? (^structure-ref obj 1) id)
                                (^return (^bool #t))
                                (^assign obj (^structure-ref obj 4)))))) ;; super
           (^return (^bool #f)))))))

  (univ-define-rtlib-feature 'make_interned_symbol
   (univ-rtlib-feature-method
    '(public)
    'symbol
    (list (univ-field 'hname 'str))
    "\n"
    '()
    (lambda (ctx)
      (let ((hname (^local-var 'hname))
            (obj (^local-var 'obj)))
        (^ (^var-declaration
            'symbol
            obj
            (^dict-get-or-null 'symbol
                               (^rts-field-use-priv 'symbol_table)
                               hname))
           (^if (^null? obj)
                (^ (^assign obj
                            (^symbol-box-uninterned
                             hname
                             (^str->string hname)
                             (^fixnum-box
                              (^call-prim
                               (^rts-method-use 'str_hash)
                               hname))))
                   (^assign (^field 'interned obj)
                            (^obj #t))
                   (^dict-set 'symbol
                              (^rts-field-use-priv 'symbol_table)
                              hname
                              obj)))
           (^return obj))))))

  (univ-define-rtlib-feature 'symbol_table
   (univ-rtlib-feature-field-priv '(dict str symbol)
                                  (lambda (ctx)
                                    (^empty-dict '(dict str symbol)))))

  (univ-define-rtlib-feature 'keyword
   (univ-rtlib-feature-class
    '() ;; properties
    'scmobj ;; extends
    '() ;; class-fields
    (list (univ-field 'hname 'str #f '(public)) ;; instance-fields
          (univ-field 'name 'scmobj #f '(public))
          (univ-field 'hash 'scmobj #f '(public))
          (univ-field 'interned 'scmobj #f '(public)))
    '() ;; class-methods
    (lambda (ctx) ;; instance-methods
      (list
       (univ-method
        (univ-tostr-method-name ctx)
        '(public)
        'str
        '()
        '()
        (univ-emit-fn-body
         ctx
         "\n"
         (lambda (ctx)
           (^return (^field 'hname (^this)))))
        (^type 'keyword))))))

  (univ-define-rtlib-feature 'make_interned_keyword
   (univ-rtlib-feature-method
    '(public)
    'keyword
    (list (univ-field 'hname 'str))
    "\n"
    '()
    (lambda (ctx)
      (let ((hname (^local-var 'hname))
            (obj (^local-var 'obj)))
        (^ (^var-declaration
            'keyword
            obj
            (^dict-get-or-null 'keyword
                               (^rts-field-use-priv 'keyword_table)
                               hname))
           (^if (^null? obj)
                (^ (^assign obj
                            (^keyword-box-uninterned
                             hname
                             (^str->string hname)
                             (^fixnum-box
                              (^call-prim
                               (^rts-method-use 'str_hash)
                               hname))))
                   (^assign (^field 'interned obj)
                            (^obj #t))
                   (^dict-set 'keyword
                              (^rts-field-use-priv 'keyword_table)
                              hname
                              obj)))
           (^return obj))))))

  (univ-define-rtlib-feature 'keyword_table
   (univ-rtlib-feature-field-priv '(dict str keyword)
                                  (lambda (ctx)
                                    (^empty-dict '(dict str keyword)))))

  ;;---------------------------------------------------------------------------

  (for-each
   (lambda (num)
     (let ((name (string->symbol (string-append "continuation_capture" (number->string num)))))
       (univ-define-rtlib-feature name
        (lambda (ctx feature)
          (continuation-capture-procedure ctx num #f)))))
   '(1 2 3 4))

  (for-each
   (lambda (num)
     (let ((name (string->symbol (string-append "thread_save" (number->string num)))))
       (univ-define-rtlib-feature name
        (lambda (ctx feature)
          (continuation-capture-procedure ctx num #t)))))
   '(1 2 3 4))

  (for-each
   (lambda (num)
     (let ((name (string->symbol (string-append "continuation_graft_no_winding" (number->string num)))))
       (univ-define-rtlib-feature name
        (lambda (ctx feature)
          (continuation-graft-no-winding-procedure ctx num #f)))))
   '(2 3 4 5))

  (for-each
   (lambda (num)
     (let ((name (string->symbol (string-append "thread_restore" (number->string num)))))
       (univ-define-rtlib-feature name
        (lambda (ctx feature)
          (continuation-graft-no-winding-procedure ctx num #t)))))
   '(2 3 4 5))

  (univ-define-rtlib-feature 'continuation_return_no_winding2
   (lambda (ctx feature)
     (continuation-return-no-winding-procedure ctx 2)))

  (univ-define-rtlib-feature 'glo-real-time-milliseconds
   (lambda (ctx feature)
     (univ-defs-combine
      (univ-jumpable-declaration-defs
       ctx
       #t
       (gvm-proc-use ctx "real-time-milliseconds")
       'entrypt
       '()
       (list (univ-field 'id 'int (^int 0) '(inherited))
             (univ-field 'parent 'parententrypt (^null) '(inherited))
             (univ-field 'nfree 'int (^int -1) '(inherited)))
       (univ-emit-fn-body
        ctx
        "\n"
        (lambda (ctx)
          (^ (case (target-name (ctx-target ctx))

               ((js java go)
                (^setreg 1
                         (^fixnum-box
                          (^conv* 'int
                                  (^parens
                                   (^- (univ-get-time ctx)
                                       (^rts-field-use-priv 'start_time)))))))

               ((python php ruby)
                (^setreg 1
                         (^fixnum-box
                          (^float-toint
                           (^* 1000
                               (^parens
                                (^- (univ-get-time ctx)
                                    (^rts-field-use-priv 'start_time))))))))

               (else
                (compiler-internal-error
                 "univ-rtlib-feature glo-real-time-milliseconds, unknown target")))
             (^return
              (^downupcast* 'returnpt 'jumpable (^getreg 0)))))))
      (rts-init
       (lambda (ctx)
         (^setglo 'real-time-milliseconds
                  (^conv*
                   'scmobj
                   (univ-emit-this-mod-jumpable
                    ctx
                    (gvm-proc-use ctx "real-time-milliseconds")
                    #f))))))))

  (for-each
   (lambda (num)
     (let ((name (string->symbol (string-append "apply" (number->string num)))))
       (univ-define-rtlib-feature name
        (lambda (ctx feature)
          (apply-procedure ctx num)))))
   '(2 3 4 5))

  (univ-define-rtlib-feature 'check_heap_limit0
    (univ-rtlib-feature-method
     '(public)
     'jumpable
     '()
     "\n"
     '()
     (lambda (ctx)
       (^ (^setreg 1 (^void-obj))
          (^return
           (^downupcast* 'returnpt 'jumpable (^getreg 0)))))))

  (let ()

    (define (to-type ctx type expr)
      (if (eq? type 'bigint)
          (case (target-name (ctx-target ctx))
            ((js)
             (^ (^type 'bigint) (^parens expr)))
            ((python)
             (^ "getattr(__builtins__,\"long\",int)" (^parens expr)))
            (else
             expr))
          expr))

    (define (from-type ctx type expr)
      (if (eq? type 'bigint)
          (case (target-name (ctx-target ctx))
            ((js)
             (^ (^type 'number) (^parens expr)))
            ((python)
             (^ (^type 'int) (^parens expr)))
            (else
             expr))
          expr))

    (define (bignum_from type)
      (univ-rtlib-feature-method
       '(public)
       'scmobj
       (list (univ-field 'n type))
       "\n"
       '()
       (lambda (ctx)
         (let ((n (^local-var 'n))
               (m (^local-var 'm))
               (nbdig (^local-var 'nbdig))
               (digits (^local-var 'digits))
               (i (^local-var 'i)))

           (define (logical-shift-u32 expr shift)
             (case (target-name (ctx-target ctx))
               ((js java)
                (^>>> expr (^int shift)))
               (else
                (^bitand (^>> expr (^int shift))
                         (^int (- (expt 2 (- 32 shift)) 1))))))

           (^ (^var-declaration
               type
               m
               n)
              (^var-declaration
               'int
               nbdig
               (^int 0))
              (if (eq? type 'u32)
                  (^ (^while (^!= m (^int 0))
                             (^ (^assign m
                                         (logical-shift-u32 m univ-mdigit-width))
                                (^inc-by nbdig 1)))
                     (^if (^= nbdig (^int 0))
                          (^assign nbdig (^int 1))))
                  (^ (^while (^or (^< m (^int (- (quotient univ-mdigit-base 4))))
                                  (^> m (^int (quotient univ-mdigit-base-minus-1 4))))
                             (^ (^assign m
                                         (^>> m (to-type
                                                 ctx
                                                 type
                                                 (^int univ-mdigit-width))))
                                (^inc-by nbdig 1)))
                     (^inc-by nbdig 1)))
              (^var-declaration
               '(array bigdigit)
               digits
               (^new-array 'bigdigit nbdig))
              (^var-declaration
               'int
               i
               (^int 0))
              (^while (^< i nbdig)
                      (^ (^assign (^array-index digits i)
                                  (^cast* 'bigdigit
                                          (from-type
                                           ctx
                                           type
                                           (^bitand
                                            n
                                            (to-type
                                             ctx
                                             type
                                             (^int univ-mdigit-base-minus-1))))))
                         (^assign n
                                  (if (eq? type 'u32)
                                      (logical-shift-u32 n univ-mdigit-width)
                                      (^>> n
                                           (to-type
                                            ctx
                                            type
                                            (^int univ-mdigit-width)))))
                         (^inc-by i 1)))
              (^return
               (^new 'bignum
                     digits)))))))

    (define (bignum_to type)
      (univ-rtlib-feature-method
       '(public)
       type
       (list (univ-field 'n 'scmobj))
       "\n"
       '()
       (lambda (ctx)
         (let ((n (^local-var 'n))
               (nbdig (^local-var 'nbdig))
               (digits (^local-var 'digits))
               (i (^local-var 'i))
               (result (^local-var 'result)))
           (^ (^var-declaration
               '(array bigdigit)
               digits
               (^bignum-digits n))
              (^var-declaration
               'int
               nbdig
               (^array-length digits))
              (^var-declaration
               'int
               i
               (^- nbdig (^int 1)))
              (^var-declaration
               type
               result
               (to-type
                ctx
                type
                (if (eq? type 'u32)
                    (^int 0)
                    (^array-index digits i))))
              (if (eq? type 'u32)
                  (^)
                  (^if (^> result (quotient univ-mdigit-base-minus-1 2))
                       (^inc-by result
                                (to-type
                                 ctx
                                 type
                                 (- univ-mdigit-base)))))
              (^while (if (eq? type 'u32)
                          (^>= i 0)
                          (^> i 0))
                      (^ (if (eq? type 'u32)
                             (^)
                             (^inc-by i -1))
                         (^assign result
                                  (^+ (^* result
                                          (to-type
                                           ctx
                                           type
                                           (^int univ-mdigit-base)))
                                      (to-type
                                       ctx
                                       type
                                       (^array-index digits i))))
                         (if (eq? type 'u32)
                             (^inc-by i -1)
                             (^))))
              (^return
               result))))))

    (univ-define-rtlib-feature 'bignum_from_u32    (bignum_from 'u32))
    (univ-define-rtlib-feature 'bignum_from_s32    (bignum_from 's32))
    (univ-define-rtlib-feature 'bignum_from_bigint (bignum_from 'bigint))

    (univ-define-rtlib-feature 'bignum_to_u32    (bignum_to 'u32))
    (univ-define-rtlib-feature 'bignum_to_s32    (bignum_to 's32))
    (univ-define-rtlib-feature 'bignum_to_bigint (bignum_to 'bigint))

    (univ-define-rtlib-feature 'u32_box
      (univ-rtlib-feature-method
       '(public)
       'scmobj
       (list (univ-field 'n 'u32))
       "\n"
       '()
       (lambda (ctx)
         (let ((n (^local-var 'n)))
           (^if (^and (^<= (^int 0) n)
                      (^<= n (^int univ-fixnum-max)))
                (^return
                 (^fixnum-box n))
                (^return
                 (^call-prim
                  (^rts-method-use 'bignum_from_u32)
                  n)))))))

    (univ-define-rtlib-feature 'u32_unbox
      (univ-rtlib-feature-method
       '(public)
       'u32
       (list (univ-field 'n 'scmobj))
       "\n"
       '()
       (lambda (ctx)
         (let ((n (^local-var 'n)))
           (^if (^fixnum? n)
                (^return
                 (^fixnum-unbox n))
                (^return
                 (^call-prim
                  (^rts-method-use 'bignum_to_u32)
                  n)))))))

    (univ-define-rtlib-feature 's32_box
      (univ-rtlib-feature-method
       '(public)
       'scmobj
       (list (univ-field 'n 's32))
       "\n"
       '()
       (lambda (ctx)
         (let ((n (^local-var 'n)))
           (^if (^and (^<= (^int univ-fixnum-min) n)
                      (^<= n (^int univ-fixnum-max)))
                (^return
                 (^fixnum-box n))
                (^return
                 (^call-prim
                  (^rts-method-use 'bignum_from_s32)
                  n)))))))

    (univ-define-rtlib-feature 's32_unbox
      (univ-rtlib-feature-method
       '(public)
       's32
       (list (univ-field 'n 'scmobj))
       "\n"
       '()
       (lambda (ctx)
         (let ((n (^local-var 'n)))
           (^if (^fixnum? n)
                (^return
                 (^fixnum-unbox n))
                (^return
                 (^call-prim
                  (^rts-method-use 'bignum_to_s32)
                  n))))))))

)


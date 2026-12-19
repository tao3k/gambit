;;;----------------------------------------------------------------------------
;;
;; Parse tree manipulation module: (part 1)
;; ------------------------------

;; This module contains procedures to construct the parse tree of a Scheme
;; expression and manipulate the parse tree.

(define next-node-stamp #f)

(define (node-children-set! x y)
  (vector-set! x 2 y)
  (for-each (lambda (child) (node-parent-set! child x)) y)
  (node-fv-invalidate! x))

(define (node-fv-invalidate! x)
  (let loop ((node x))
    (if node
      (begin
        (node-fv-set! node #t)
        (node-bfv-set! node #t)
        (loop (node-parent node))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Procedures to create parse tree nodes and extract sub-nodes.

(define (new-cst source env val)
  (make-cst #f '() #t #t env source val))

(define (new-ref source env var)
  (let ((node (make-ref #f '() #t #t env source var)))
    (var-refs-set! var (ptset-adjoin (var-refs var) node))
    node))

(define (new-ref-extended-bindings source name env)
  (new-ref source (add-extended-bindings env)
    (env-lookup-global-var env name)))

(define (new-set source env var val)
  (let ((node (make-set #f (list val) #t #t env source var)))
    (var-sets-set! var (ptset-adjoin (var-sets var) node))
    (node-parent-set! val node)
    node))

(define (set-val x)
  (if (set? x)
    (car (node-children x))
    (compiler-internal-error "set-val, 'set' node expected" x)))

(define (new-def source env var val)
  (let ((node (make-def #f (list val) #t #t env source var)))
    (var-sets-set! var (ptset-adjoin (var-sets var) node))
    (node-parent-set! val node)
    node))

(define (def-val x)
  (if (def? x)
    (car (node-children x))
    (compiler-internal-error "def-val, 'def' node expected" x)))

(define (new-tst source env pre con alt)
  (let ((node (make-tst #f (list pre con alt) #t #t env source)))
    (node-parent-set! pre node)
    (node-parent-set! con node)
    (node-parent-set! alt node)
    node))

(define (tst-pre x)
  (if (tst? x)
    (car (node-children x))
    (compiler-internal-error "tst-pre, 'tst' node expected" x)))

(define (tst-con x)
  (if (tst? x)
    (cadr (node-children x))
    (compiler-internal-error "tst-con, 'tst' node expected" x)))

(define (tst-alt x)
  (if (tst? x)
    (caddr (node-children x))
    (compiler-internal-error "tst-alt, 'tst' node expected" x)))

(define (new-conj source env pre alt)
  (let ((node (make-conj #f (list pre alt) #t #t env source)))
    (node-parent-set! pre node)
    (node-parent-set! alt node)
    node))

(define (conj-pre x)
  (if (conj? x)
    (car (node-children x))
    (compiler-internal-error "conj-pre, 'conj' node expected" x)))

(define (conj-alt x)
  (if (conj? x)
    (cadr (node-children x))
    (compiler-internal-error "conj-alt, 'conj' node expected" x)))

(define (new-disj source env pre alt)
  (let ((node (make-disj #f (list pre alt) #t #t env source)))
    (node-parent-set! pre node)
    (node-parent-set! alt node)
    node))

(define (disj-pre x)
  (if (disj? x)
    (car (node-children x))
    (compiler-internal-error "disj-pre, 'disj' node expected" x)))

(define (disj-alt x)
  (if (disj? x)
    (cadr (node-children x))
    (compiler-internal-error "disj-alt, 'disj' node expected" x)))

(define (new-prc source env name c-name parms opts keys rest? body)
  (let* ((children
          (list body))
         (node
          (make-prc #f children #t #t env source
                    name c-name parms opts keys rest? #f)))
    (for-each (lambda (x) (var-bound-set! x node)) parms)
    (node-parent-set! body node)
    node))

(define (prc-body x)
  (if (prc? x)
    (car (node-children x))
    (compiler-internal-error "prc-body, 'proc' node expected" x)))

(define (prc-req-and-opt-parms-only? x)
  (and (not (prc-keys x))
       (not (prc-rest? x))))

(define (prc-proc-obj-get x)
  (or (prc-proc-obj x)
      (let ((proc-obj
             (make-proc-obj ;; create proc-obj that will be modified later
              "*anonymous*" ;; name
              #f            ;; c-name
              #f            ;; primitive?
              #f            ;; code
              0             ;; call-pat
              #t            ;; side-effects?
              '()           ;; strict-pat
              0             ;; lift-pat
              '(#f)         ;; type
              #f)))         ;; standard
        (prc-proc-obj-set! x proc-obj)
        proc-obj)))

(define (new-call source env oper args)
  (let ((node (make-app #f (cons oper args) #t #t env source)))
    (node-parent-set! oper node)
    (for-each (lambda (x) (node-parent-set! x node)) args)
    node))

(define (new-call* source env oper args)
  (new-call source env oper args))

(define (app-oper x)
  (if (app? x)
    (car (node-children x))
    (compiler-internal-error "app-oper, 'call' node expected" x)))

(define (app-args x)
  (if (app? x)
    (cdr (node-children x))
    (compiler-internal-error "app-args, 'call' node expected" x)))

(define (oper-pos? node)
  (let ((parent (node-parent node)))
    (if parent
      (and (app? parent)
           (eq? (app-oper parent) node))
      #f)))

(define (new-fut source env val)
  (let ((node (make-fut #f (list val) #t #t env source)))
    (node-parent-set! val node)
    node))

(define (fut-val x)
  (if (fut? x)
    (car (node-children x))
    (compiler-internal-error "fut-val, 'fut' node expected" x)))

(define (new-disj-call source env pre oper alt)
  (new-call* source env
    (let* ((temp (new-temp-variable source 'cond-temp))
           (parms (list temp))
           (inner-env (env-frame env parms)))
      (new-prc source env #f #f parms '() #f #f
        (new-tst source inner-env
          (new-ref source inner-env temp)
          (new-call* source inner-env
            oper
            (list (new-ref source inner-env temp)))
          alt)))
    (list pre)))

(define (new-seq source env before after)
  (let ((temp (new-temp-variable source 'begin-temp)))
    (new-call* source env
      (new-prc source env #f #f (list temp) '() #f #f
        after)
      (list before))))

(define (new-let ptree proc vars vals body)
  (if (pair? vars)
    (new-call (node-source ptree) (node-env ptree)
      (new-prc (node-source proc) (node-env proc)
        (prc-name proc)
        (prc-c-name proc)
        vars
        '()
        #f
        #f
        body)
      vals)
    body))

(define temp-variable-stamp #f)

(define (new-temp-variable-name name)
  (string->symbol
   (string-append (symbol->string name)
                  "."
                  (number->string (temp-variable-stamp)))))

(define (new-temp-variable source name)
  (make-var (new-temp-variable-name name)
            #t
            (ptset-empty)
            (ptset-empty)
            source
            #t))

(define (new-variables sources)
  (map new-variable sources))

(define (new-variable source)
  (make-var (source-code source)
            #t
            (ptset-empty)
            (ptset-empty)
            source
            #f))

(define (set-prc-names! vars vals)
  (let loop ((vars vars) (vals vals))
    (if (not (null? vars))
      (let ((var (car vars))
            (val (car vals)))
        (if (prc? val)
          (prc-name-set! val (symbol->string (var-name var))))
        (loop (cdr vars) (cdr vals))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Procedures to get variable classes from nodes.

(define (free-variables node) ; set of free variables used in the expression
  (if (eq? (node-fv node) #t)
    (let ((x (varset-union-multi (map free-variables (node-children node)))))
      (node-fv-set! node
        (cond ((cst? node)
               (let ((val (cst-val node)))
                 (if (proc-obj? val)
                     (varset-adjoin
                      x
                      (env-lookup-global-var
                       (node-env node)
                       (string->symbol (proc-obj-name val))))
                     x)))
              ((ref? node)
               (varset-adjoin x (ref-var node)))
              ((set? node)
               (varset-adjoin x (set-var node)))
              ((prc? node)
               (varset-difference x (bound-variables node)))
              ((and (app? node) (prc? (app-oper node)))
               (varset-difference x (bound-variables (app-oper node))))
              (else
               x)))))
  (node-fv node))

(define (bound-free-variables node) ; set of bound free variables used in expr
  (if (eq? (node-bfv node) #t)
    (node-bfv-set! node
     (list->varset (keep bound? (varset->list (free-variables node))))))
  (node-bfv node))

(define (bound-variables node) ; set of variables bound by a procedure
  (list->varset (prc-parms node)))

(define (mutable? var) ; var must be a bound variable (i.e. non-global)
  (not (ptset-empty? (var-sets var))))

(define (bound? var)
  (var-bound var))

(define (global? var)
  (not (bound? var)))

(define (global-single-def var)
  ;; get definition of a global if it is only defined once and it will
  ;; never change
  (let ((sets (ptset->list (var-sets var))))
    (and (pair? sets)
         (null? (cdr sets))
         (def? (car sets))
         (block-compilation? (node-env (car sets)))
         (def-val (car sets)))))

(define (global-ref-proc-obj node)
  (and (ref? node)
       (global? (ref-var node))
       (let ((val (global-single-def (ref-var node))))
         (if (and val (prc? val))
             (prc-proc-obj-get val)
             (global-standard-proc-obj node)))))

(define (global-proc-obj node)
  (global-standard-proc-obj node))

(define (global-standard-proc-obj node)
  (let* ((var (ref-var node))
         (name (var-name var)))
    (standard-proc-obj (target.prim-info name)
                       name
                       (node-env node))))

(define (global-singly-bound? node)
  (or (global-single-def (ref-var node))
      (global-standard-proc-obj node)))

(define (app->specialized-proc node)
  (let ((oper (app-oper node))
        (args (app-args node))
        (env (node-env node)))
    (specialize-app oper args env)))

(define (specialize-app oper args env)
  (specialize-proc
   (cond ((cst? oper)
          (let ((val (cst-val oper)))
            (and (proc-obj? val)
                 val)))
         ((ref? oper)
          (and (global? (ref-var oper))
               (global-proc-obj oper)))
         (else
          #f))
   args
   env))

(define (specialize-proc proc args env)
  (and proc
       (nb-args-conforms? (length args) (proc-obj-call-pat proc))
       (let loop ((proc proc))
         (let ((spec
                ((proc-obj-specialize proc)
                 env
                 (map (lambda (arg)
                        (if (cst? arg)
                            (cst-val arg)
                            (or (global-ref-proc-obj arg)
                                void-object)))
                      args))))
           (if (eq? spec proc)
             proc
             (loop spec))))))

(define (nb-args-conforms? n call-pat)
  (pattern-member? n call-pat))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Declarations.

;; Dialect related declarations:
;;
;; (ieee-scheme)     use IEEE Scheme
;; (r4rs-scheme)     use R4RS Scheme
;; (r5rs-scheme)     use R5RS Scheme
;; (gambit-scheme)   use Gambit Scheme
;; (multilisp)       use Multilisp
;;
;; Partial-evaluation declarations:
;;
;; (constant-fold)                       can constant-fold primitives
;; (not constant-fold)                   can't constant-fold primitives
;;
;; Lambda-lifting declarations:
;;
;; (lambda-lift)                         can lambda-lift user procedures
;; (not lambda-lift)                     can't lambda-lift user procedures
;;
;; Inlining declarations:
;;
;; (inline)                              compiler may inline user procedures
;; (not inline)                          no user procedure will be inlined
;;
;; (inline-primitives)                   can inline all primitives
;; (inline-primitives <var1> ...)        can inline primitives <var1> ...
;; (not inline-primitives)               can't inline any primitives
;; (not inline-primitives <var1> ...)    can't inline primitives <var1> ...
;;
;; (inlining-limit n)                    inlined user procedures must not be
;;                                       bigger than 'n'
;;
;; Compilation strategy declarations:
;;
;; (block)     global vars defined are only mutated by code in the current file
;; (separate)  global vars defined can be mutated by other code
;;
;; (core)      toplevel expressions and definitions must be compiled to code
;; (not core)  toplevel expressions and definitions belong to another module
;;
;; Global variable binding declarations:
;;
;; (standard-bindings)                  compiler can assume standard bindings
;; (standard-bindings <var1> ...)       assume st. bind. for vars specified
;; (not standard-bindings)              can't assume st. bind. for any var
;; (not standard-bindings <var1> ...)   can't assume st. bind. for vars spec.
;;
;; (extended-bindings)                  compiler can assume extended bindings
;; (extended-bindings <var1> ...)       assume ext. bind. for vars specified
;; (not extended-bindings)              can't assume ext. bind. for any var
;; (not extended-bindings <var1> ...)   can't assume ext. bind. for vars spec.
;;
;; (run-time-bindings)                  should check bindings at run-time
;; (run-time-bindings <var1> ...)       check at run-time for vars specified
;; (not run-time-bindings)              should not check bindings at run-time
;; (not run-time-bindings <var1> ...)   don't check at run-time for vars specified
;;
;; Code safety declarations:
;;
;; (safe)                              runtime errors won't crash system
;; (not safe)                          assume program doesn't contain errors
;;
;; (warnings)                          show warnings
;; (not warnings)                      suppress warnings
;;
;; Interrupt checking declarations:
;;
;; (interrupts-enabled)                allow interrupts
;; (not interrupts-enabled)            disallow interrupts
;;
;; Environment map declarations:
;;
;; (environment-map)                   generate environment maps
;; (not environment-map)               don't generate environment maps
;;
;; Proper tail calls declarations:
;;
;; (proper-tail-calls)                 generate proper tail calls
;; (not proper-tail-calls)             don't generate proper tail calls
;;
;; Proper procedure identity declarations:
;;
;; (generative-lambda)                 generate closures even when no free vars
;; (not generative-lambda)             don't generate closures when no free vars
;;
;; Optimizing dead local variables declarations:
;;
;; (optimize-dead-local-variables)     optimize dead local variables
;; (not optimize-dead-local-variables) don't optimize dead local variables
;;
;; Optimizing dead definitions declarations:
;;
;; (optimize-dead-definitions)                compiler can remove dead defs.
;; (optimize-dead-definitions <var1> ...)     only for these var defs.
;; (not optimize-dead-definitions)            can't remove dead defs.
;; (not optimize-dead-definitions <var1> ...) only for these var defs.

(define-flag-decl ieee-scheme-sym   'dialect)
(define-flag-decl r4rs-scheme-sym   'dialect)
(define-flag-decl r5rs-scheme-sym   'dialect)
(define-flag-decl gambit-scheme-sym 'dialect)
(define-flag-decl multilisp-sym     'dialect)

(define-boolean-decl constant-fold-sym)

(define-boolean-decl lambda-lift-sym)

(define-boolean-decl inline-sym)
(define-namable-boolean-decl inline-primitives-sym)
(define-parameterized-decl inlining-limit-sym #f)

(define-flag-decl block-sym    'compilation-strategy)
(define-flag-decl separate-sym 'compilation-strategy)

(define-boolean-decl core-sym)

(define-namable-boolean-decl standard-bindings-sym)
(define-namable-boolean-decl extended-bindings-sym)
(define-namable-boolean-decl run-time-bindings-sym)

(define-boolean-decl safe-sym)
(define-boolean-decl zero-gc-sym)
(define-boolean-decl zero-gc-bare-sym)
(define-boolean-decl zero-gc-bare-f32-sym)
(define-namable-boolean-decl zero-gc-extern-sym)
(define-namable-boolean-decl zero-gc-export-sym)

(define-boolean-decl warnings-sym)

(define-boolean-decl interrupts-enabled-sym)
(define-boolean-decl poll-on-return-sym)

(define-boolean-decl debug-sym)
(define-boolean-decl debug-location-sym)
(define-boolean-decl debug-source-sym)
(define-boolean-decl debug-environments-sym)

(define-boolean-decl environment-map-sym) ;; deprecated: use debug-environments

(define-boolean-decl proper-tail-calls-sym)

(define-boolean-decl generative-lambda-sym)

(define-boolean-decl optimize-dead-local-variables-sym)

(define-namable-boolean-decl optimize-dead-definitions-sym)

(define (scheme-dialect env) ; returns dialect in effect
  (declaration-value 'dialect #f gambit-scheme-sym env))

(define (constant-fold? env) ; true iff should constant-fold primitives
  (declaration-value constant-fold-sym #f #t env))

(define (lambda-lift? env) ; true iff should lambda-lift
  (declaration-value lambda-lift-sym #f #t env))

(define (inline? env) ; true iff should inline
  (declaration-value inline-sym #f #t env))

(define (inline-primitive? name env) ; true iff name can be inlined
  (declaration-value inline-primitives-sym name #t env))

(define (add-not-inline-primitives env)
  (env-declare env (list inline-primitives-sym #f)))

(define (inlining-limit env) ; returns the inlining limit
  (max 0 (min 1000000 (declaration-value inlining-limit-sym #f 370 env))))

(define (block-compilation? env) ; true iff block compilation strategy
  (eq? (declaration-value 'compilation-strategy #f separate-sym env)
       block-sym))

(define (core? env) ; true iff core code
  (declaration-value core-sym #f #t env))

(define (standard-binding? name env) ; true iff name's binding is standard
  (declaration-value standard-bindings-sym name #f env))

(define (extended-binding? name env) ; true iff name's binding is extended
  (declaration-value extended-bindings-sym name #f env))

(define (add-extended-bindings env)
  (env-declare env (list extended-bindings-sym #t)))

(define (run-time-binding? name env) ; true iff name's binding is checked at run-time
  (declaration-value run-time-bindings-sym name #t env))

(define (remove-std-ext-rt-bindings env)
  (env-declare (env-declare (env-declare env
                                         (list standard-bindings-sym #f))
                            (list extended-bindings-sym #f))
               (list run-time-bindings-sym #f)))

(define (safe? env) ; true iff system should prevent fatal runtime errors
  (declaration-value safe-sym #f #t env))

(define (add-safe env)
  (env-declare env (list safe-sym #t)))

(define (add-not-safe env)
  (env-declare env (list safe-sym #f)))

(define (zero-gc? env) ; true iff procedure is statically verified zero-GC
  (declaration-value zero-gc-sym #f #f env))

(define (zero-gc-bare? env) ; true iff module emits freestanding C99 static-arena profile
  (or (declaration-value zero-gc-bare-sym #f #f env)
      (declaration-value zero-gc-bare-f32-sym #f #f env)))

(define (zero-gc-bare-f32? env) ; true iff freestanding C99 forbids f64 (e.g. Cortex-M4F)
  (declaration-value zero-gc-bare-f32-sym #f #f env))

(define (zero-gc-extern? env sym) ; true iff external global sym is declared zero-GC
  (declaration-value zero-gc-extern-sym sym #f env))

(define (zero-gc-export? env sym) ; true iff top-level sym exports a zero-GC linker witness
  (declaration-value zero-gc-export-sym sym #f env))

(define zero-gc-sig-valid-param-types
  '(f64 f32 s64 u64 s32 u32 fixnum bool f64vec f32vec s64vec u64vec u8vec))

(define zero-gc-sig-valid-ret-types
  '(f64 f32 s64 u64 s32 u32 fixnum bool void))

(define (parse-zero-gc-sig-entry entry-src)
  (let ((entry (source->expression entry-src)))
    (if (not (and (pair? entry) (symbol? (car entry))))
        (pt-syntax-error entry-src "Ill-formed zero-gc-sig entry: expected (name arg-type ... -> ret-type)")
        (let ((full-name (car entry)))
          (let loop ((rest (cdr entry)) (params '()))
            (cond ((null? rest)
                   (pt-syntax-error entry-src "zero-gc-sig entry missing '-> ret-type'"))
                  ((eq? (car rest) '->)
                   (if (and (pair? (cdr rest))
                            (null? (cddr rest))
                            (memq (cadr rest) zero-gc-sig-valid-ret-types))
                       (cons full-name (cons (reverse params) (cadr rest)))
                       (pt-syntax-error entry-src "Ill-formed zero-gc-sig return type")))
                  ((memq (car rest) zero-gc-sig-valid-param-types)
                   (loop (cdr rest) (cons (car rest) params)))
                  (else
                   (pt-syntax-error entry-src "Unknown zero-gc-sig parameter type"))))))))

(define (zero-gc-sig env sym) ; returns `(param-types . ret-type)` or `#f`
  (let loop ((lst (env-decl-ref env)))
    (if (pair? lst)
        (let ((d (car lst)))
          (if (eq? (car d) zero-gc-sig-sym)
              (let ((hit (assq sym (cdr d))))
                (if hit
                    (cdr hit)
                    (loop (cdr lst))))
              (loop (cdr lst))))
        #f)))

(define (warnings? env) ; true iff warnings are not suppressed
  (declaration-value warnings-sym #f #t env))

(define (intrs-enabled? env) ; true iff interrupt checks should be generated
  (declaration-value interrupts-enabled-sym #f #t env))

(define (add-not-interrupts-enabled env)
  (env-declare env (list interrupts-enabled-sym #f)))

(define (poll-on-return? env) ; true when interrupt checks should be generated on procedure returns
  (declaration-value poll-on-return-sym #f #f env))

(define (debug? env) ; true iff debugging information should be generated
  (declaration-value debug-sym #f compiler-option-debug env))

(define (debug-location? env) ; true iff source code location debugging information should be generated
  (declaration-value debug-location-sym #f compiler-option-debug-location env))

(define (debug-source? env) ; true iff source code debugging information should be generated
  (declaration-value debug-source-sym #f compiler-option-debug-source env))

(define (debug-environments? env) ; true iff environment debugging information should be generated
  (declaration-value debug-environments-sym #f compiler-option-debug-environments env))

(define (environment-map? env) ; true iff environment map should be generated
  (declaration-value environment-map-sym #f #f env))

(define (proper-tail-calls? env) ; true iff proper tail calls should be generated
  (declaration-value proper-tail-calls-sym #f #t env))

(define (add-proper-tail-calls env)
  (env-declare env (list proper-tail-calls-sym #t)))

(define (generative-lambda? env) ; true iff closures should be created even when there are no free variables
  (declaration-value generative-lambda-sym #f #f env))

(define (optimize-dead-local-variables? env) ; true iff dead local variables should be optimized
  (declaration-value optimize-dead-local-variables-sym #f #t env))

(define (optimize-dead-definitions? name env) ; true iff dead definition of name should be optimized
  (declaration-value optimize-dead-definitions-sym name #f env))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Dialect info.

(define (standard-proc-obj proc name env)
  (and proc
       (standard-procedure?
        proc
        (standard-binding? name env)
        (extended-binding? name env)
        (scheme-dialect env))
       proc))

(define (standard-procedure? proc std? ext? dialect)
  (let ((standard (proc-obj-standard proc)))
    (if (eq? standard 'extended)
      ext?
      (and std?
           (or (eq? standard 'ieee)
               (and (not (eq? dialect ieee-scheme-sym))
                    (or (eq? standard 'r4rs)
                        (and (not (eq? dialect r4rs-scheme-sym))
                             (or (eq? standard 'r5rs)
                                 (not (eq? dialect r5rs-scheme-sym)))))))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; (parse-program program env module-ref proc) returns a (non-empty)
;; list of parse trees, one for each top-level expression in the program.
;; An artificial reference of the constant #f is added to the program
;; if it is otherwise empty.

(define (parse-program program env module-ref proc)

  (define (parse-exprs exprs env lst cont)
    (if (null? exprs)
      (cont env lst)
      (let ((source (car exprs)))

        (cond ((macro-expr? source env)
               (parse-exprs
                 (cons (macro-expand source env) (cdr exprs))
                 env
                 lst
                 cont))

              ((**begin-cmd-or-expr? source env)
               (parse-exprs
                 (append (begin-body source) (cdr exprs))
                 env
                 lst
                 cont))

              ((**define-expr? source env)
               (let* ((var-source (definition-name source env))
                      (var (source-code var-source))
                      (v (env-lookup-var env var var-source)))

                 (if *ptree-port*
                   (begin
                     (display "  " *ptree-port*)
                     (write (var-name v) *ptree-port*)
                     (newline *ptree-port*)))

                 (let ((node (pt (definition-value source) env 'true)))
                   (set-prc-names! (list v) (list node))
                   (parse-exprs
                     (cdr exprs)
                     env
                     (cons (new-def source env v node)
                           lst)
                     cont))))

              ((**define-values-expr? source env)
               (let* ((formals-src (define-values-formals source))
                      (body-src (define-values-body source)))
                 (extract-values-formals
                  formals-src
                  env
                  '()
                  (lambda (pattern-and-vars seen)
                    (let* ((pattern (car pattern-and-vars))
                           (vars-source (cdr pattern-and-vars)))
                      (gen-bind-multiple
                       pattern
                       (map (lambda (var-source)
                              (let ((var (source-code var-source)))
                                (env-lookup-var env var var-source)))
                            vars-source)
                       body-src
                       env
                       (lambda (env cont)
                         (let* ((values-var-name
                                 (new-temp-variable-name '##define-values-temp))
                                (values-var
                                 (env-lookup-var env values-var-name body-src)))
                           (cont values-var
                                 env)))
                       (lambda (bind-values-var bind-normal-vars)
                         (let ((bind-vars
                                (if bind-values-var
                                    (cons bind-values-var bind-normal-vars)
                                    bind-normal-vars)))
                           (let loop ((bind-vars bind-vars)
                                      (lst lst))
                             (if (pair? bind-vars)
                                 (let* ((var-gen-val (car bind-vars))
                                        (v (vector-ref var-gen-val 0))
                                        (gen-val (vector-ref var-gen-val 1))
                                        (node
                                         (if (and bind-values-var
                                                  (null? (cdr bind-vars)))
                                             ;; for space safety, the last
                                             ;; binding clears the global
                                             ;; variable containing the values
                                             (let ((temp (new-temp-variable source 'last-values-temp)))
                                               (new-call* source env
                                                 (new-prc source env #f #f (list temp) '() #f #f
                                                   (new-seq source env
                                                     (new-set source env
                                                       (vector-ref bind-values-var 0)
                                                       (new-cst source env void-object))
                                                     (new-ref source env temp)))
                                                 (list (gen-val))))
                                             (gen-val))))

                                   (if *ptree-port*
                                     (begin
                                       (display "  " *ptree-port*)
                                       (write (var-name v) *ptree-port*)
                                       (newline *ptree-port*)))

                                   (set-prc-names! (list v) (list node))
                                   (loop (cdr bind-vars)
                                         (cons (new-def source env v node)
                                               lst)))
                                 (parse-exprs
                                  (cdr exprs)
                                  env
                                  lst
                                  cont)))))))))))

              ((or (**define-macro-expr? source env)
                   (**define-syntax-expr? source env))

               (if *ptree-port*
                 (begin
                   (display "  \"macro\"" *ptree-port*)
                   (newline *ptree-port*)))

               (parse-exprs
                 (cdr exprs)
                 (add-macro source env)
                 lst
                 cont))

              ((**include-expr? source env)

               (if *ptree-port*
                 (display "  " *ptree-port*))

               (let ((x (include-expr->source source *ptree-port*)))

                 (if *ptree-port*
                   (newline *ptree-port*))

                 (parse-exprs
                   (cons x (cdr exprs))
                   env
                   lst
                   cont)))

              ((**declare-expr? source env)

               (if *ptree-port*
                 (begin
                   (display "  \"declare\"" *ptree-port*)
                   (newline *ptree-port*)))

               (parse-exprs
                 (cdr exprs)
                 (add-declarations source env)
                 lst
                 cont))

              ((**namespace-expr? source env)

               (if *ptree-port*
                 (begin
                   (display "  \"namespace\"" *ptree-port*)
                   (newline *ptree-port*)))

               (parse-exprs
                 (cdr exprs)
                 (add-namespace source env)
                 lst
                 cont))

              ((**declare-scope-expr? source env)
               (let ((save (env-decl-ref env)))
                 (parse-exprs
                   (declare-scope-body source)
                   env
                   lst
                   (lambda (env lst)
                     (parse-exprs
                       (cdr exprs)
                       (env-decl-set env save)
                       lst
                       cont)))))

              ((**namespace-scope-expr? source env)
               (let ((save (env-namespace-ref env)))
                 (parse-exprs
                   (namespace-scope-body source)
                   env
                   lst
                   (lambda (env lst)
                     (parse-exprs
                       (cdr exprs)
                       (env-namespace-set env save)
                       lst
                       cont)))))

              ((**macro-scope-expr? source env)
               (let ((save (env-macros-ref env)))
                 (parse-exprs
                   (macro-scope-body source)
                   env
                   lst
                   (lambda (env lst)
                     (parse-exprs
                       (cdr exprs)
                       (env-macros-set env save)
                       lst
                       cont)))))

              ((**c-define-type-expr? source env)
               (let ((name (source-code (c-type-definition-name source)))
                     (type (c-type-definition-type source)))

                 (if *ptree-port*
                   (begin
                     (display "  \"c-define-type\"" *ptree-port*)
                     (newline *ptree-port*)))

                 (add-c-type name type)

                 (parse-exprs
                   (cdr exprs)
                   env
                   lst
                   cont)))

              ((**c-declare-expr? source env)
               (let ((body (source-code (c-declaration-body source))))

                 (if *ptree-port*
                   (begin
                     (display "  \"c-declare\"" *ptree-port*)
                     (newline *ptree-port*)))

                 (add-c-decl body)

                 (parse-exprs
                   (cdr exprs)
                   env
                   lst
                   cont)))

              ((**c-initialize-expr? source env)
               (let ((body (source-code (c-initialization-body source))))

                 (if *ptree-port*
                   (begin
                     (display "  \"c-initialize\"" *ptree-port*)
                     (newline *ptree-port*)))

                 (add-c-init body)

                 (parse-exprs
                   (cdr exprs)
                   env
                   lst
                   cont)))

              ((**c-define-expr? source env)
               (let* ((var-source (c-definition-name source))
                      (var (source-code var-source))
                      (v (env-lookup-var env var var-source))
                      (param-types (c-definition-param-types source))
                      (result-type (c-definition-result-type source))
                      (proc-name-source (c-definition-proc-name source))
                      (proc-name (source-code proc-name-source))
                      (scope-source (c-definition-scope source))
                      (scope (source-code scope-source)))

                 (if *ptree-port*
                   (begin
                     (display "  " *ptree-port*)
                     (write (var-name v) *ptree-port*)
                     (newline *ptree-port*)))

                 (build-c-define param-types result-type proc-name scope)

                 (let ((node (pt (c-definition-value source) env 'true)))
                   (set-prc-names! (list v) (list node))
                   (prc-c-name-set! node proc-name)
                   (parse-exprs
                     (cdr exprs)
                     env
                     (cons (new-def source env v node)
                           lst)
                     cont))))

              (else

               (if *ptree-port*
                 (begin
                   (display "  \"expr\"" *ptree-port*)
                   (newline *ptree-port*)))

               (parse-exprs
                 (cdr exprs)
                 env
                 (cons (pt source env 'true) lst)
                 cont))))))

  (if *ptree-port*
    (begin
      (display "Parsing:" *ptree-port*)
      (newline *ptree-port*)))

  (c-interface-begin module-ref)

  (parse-exprs
    (list program)
    env
    '()
    (lambda (env lst)

      (if *ptree-port*
        (newline *ptree-port*))

      (check-global-defs env)

      (proc (if (null? lst)
              (list (new-cst (expression->source false-object #f) env
                      false-object))
              (reverse lst))
            env
            (c-interface-end)))))


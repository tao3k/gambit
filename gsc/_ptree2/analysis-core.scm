;;;----------------------------------------------------------------------------
;;
;; Parse tree manipulation module: (part 2)
;; ------------------------------

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (normalize-program ptrees)
  (let* ((lst ptrees)
         (lst (expand-primitive-calls lst))
         (lst (assignment-convert lst))
         (lst (remove-dead-definitions lst))
         (lst (beta-reduce lst))
         (lst (remove-dead-definitions lst))
         (lst (lambda-lift lst)))

    (if (null? lst) ;; must return at least one ptree
        (list (new-cst (expression->source void-object #f) (node-env (car ptrees))
                void-object))
        lst)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; (delete-ptree ptree) removes parse tree 'ptree' from program and updates
;; references and assignments to variables.

(define (delete-ptree ptree)

  (cond ((ref? ptree)
         (let ((var (ref-var ptree)))
           (var-refs-set! var (ptset-remove (var-refs var) ptree))))

        ((set? ptree)
         (let ((var (set-var ptree)))
           (var-sets-set! var (ptset-remove (var-sets var) ptree))))

        ((def? ptree)
         (let ((var (def-var ptree)))
           (var-sets-set! var (ptset-remove (var-sets var) ptree)))))

  (for-each delete-ptree (node-children ptree)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; (clone-ptree ptree) returns a fresh copy of 'ptree'.  All the
;; bound variables (i.e. not free variables) in ptree are also copied.
;; It is assumed that 'ptree' has already been assignment-converted.

(define (clone-ptree ptree)
  (cp ptree '()))

(define (cp ptree substs)

  (define (rename-var var)
    (let ((x (assq var substs)))
      (if x (cdr x) var)))

  (cond ((cst? ptree)
         (new-cst (node-source ptree) (node-env ptree)
           (cst-val ptree)))

        ((ref? ptree)
         (let ((var (rename-var (ref-var ptree))))
           (new-ref (node-source ptree) (node-env ptree)
             var)))

        ((set? ptree)
         (let ((var (rename-var (set-var ptree))))
           (new-set (node-source ptree) (node-env ptree)
             var
             (cp (set-val ptree) substs))))

        ((def? ptree) ; guaranteed to be a toplevel definition
         (new-def (node-source ptree) (node-env ptree)
           (def-var ptree)
           (cp (def-val ptree) substs)))

        ((tst? ptree)
         (new-tst (node-source ptree) (node-env ptree)
           (cp (tst-pre ptree) substs)
           (cp (tst-con ptree) substs)
           (cp (tst-alt ptree) substs)))

        ((conj? ptree)
         (new-conj (node-source ptree) (node-env ptree)
           (cp (conj-pre ptree) substs)
           (cp (conj-alt ptree) substs)))

        ((disj? ptree)
         (new-disj (node-source ptree) (node-env ptree)
           (cp (disj-pre ptree) substs)
           (cp (disj-alt ptree) substs)))

        ((prc? ptree)
         (let* ((parms (prc-parms ptree))
                (vars (clone-vars parms)))
           (new-prc (node-source ptree) (node-env ptree)
             (prc-name ptree)
             (prc-c-name ptree)
             vars
             (prc-opts ptree)
             (prc-keys ptree)
             (prc-rest? ptree)
             (cp (prc-body ptree)
                 (append (pair-up parms vars) substs)))))

        ((app? ptree)
         (let ((oper (app-oper ptree))
               (args (app-args ptree)))
           (if (and (prc? oper) ; applying a lambda-expr is like a 'let'
                    (prc-req-and-opt-parms-only? oper)
                    (= (length (prc-parms oper)) (length args)))
             (let* ((parms (prc-parms oper))
                    (vars (clone-vars parms))
                    (new-substs (append (pair-up parms vars) substs)))
               (new-let ptree
                        oper
                        vars
                        (map (lambda (x) (cp x new-substs)) args)
                        (cp (prc-body oper) new-substs)))
             (new-call (node-source ptree) (node-env ptree)
               (cp (app-oper ptree) substs)
               (map (lambda (x) (cp x substs)) (app-args ptree))))))

        ((fut? ptree)
         (new-fut (node-source ptree) (node-env ptree)
           (cp (fut-val ptree) substs)))

        (else
         (compiler-internal-error "cp, unknown parse tree node type"))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Expansion of primitive calls
;; ----------------------------

;; (expand-primitive-calls lst) takes a list of parse-trees and returns
;; a list where each parse-tree has been replaced with an equivalent
;; parse-tree where some calls to primitive procedures have been
;; expanded into an equivalent, but probably faster, Scheme expression.

(define (expand-primitive-calls lst)
  (map epc lst))

(define (epc ptree)
  (cond ((ref? ptree)
         (epc-ref ptree))
        ((app? ptree)
         (epc-app ptree))
        (else
         (node-children-set! ptree
           (map epc
                (node-children ptree)))
         ptree)))

(define (epc-ref ptree)
  (let ((proc (and (global? (ref-var ptree))
                   (global-proc-obj ptree))))
    (if (and proc (proc-obj-standard proc))
        (let ((proc-node
               (new-cst (node-source ptree) (node-env ptree)
                 proc)))
          (delete-ptree ptree)
          proc-node)
        ptree)))

(define (epc-app ptree)
  (let* ((oper
          (app-oper ptree))
         (args
          (map epc (app-args ptree)))
         (new-oper
          (cond ((ref? oper)
                 (let ((var (ref-var oper)))
                   (if (global? var)
                     (let* ((name
                             (var-name var))
                            (proc
                             (target.prim-info name))
                            (spec
                             (specialize-proc proc args (node-env oper)))
                            (source
                             (node-source ptree))
                            (env
                             (node-env ptree)))

                       (define (generate-spec-call vars dead-end?)
                         (gen-call-maybe-dead-end source env
                           (new-cst source env
                             spec)
                           (gen-var-refs source env vars)
                           dead-end?))

                       (define (generate-original-call vars dead-end?)
                         (gen-call-maybe-dead-end source env
                           (new-ref
                            (node-source oper)
                            (remove-std-ext-rt-bindings (node-env oper))
                            var)
                           (gen-var-refs source env vars)
                           dead-end?))

                       (define (generate-run-time-binding-test gen-body)
                         (let ((vars (gen-temp-vars source args)))
                           (gen-prc source env
                             vars
                             (new-tst source env
                               (gen-eq-proc source env
                                 (new-ref
                                   (node-source oper)
                                   (node-env oper)
                                   var)
                                 proc)
                               (gen-body vars #f)
                               (generate-original-call vars #f)))))

                       (if (and spec
                                (inline-primitive? name env)
                                (or (not (eq? spec proc))
                                    ((proc-obj-inlinable? spec) env)
                                    ((proc-obj-expandable? spec) env)))
                         (let* ((std?
                                 ;; true iff it is OK to assume that the
                                 ;; global variable "name" is bound to its
                                 ;; predefined procedure
                                 (standard-proc-obj proc
                                                    name
                                                    (node-env oper)))
                                (rtb?
                                 ;; true iff the binding of the global
                                 ;; variable "name" should be checked at
                                 ;; run time
                                 (and (not std?)
                                      (run-time-binding? name
                                                         (node-env oper))))
                                (use-original-call?
                                 ;; true iff the original call should be
                                 ;; used for the out-of-line case (this
                                 ;; makes it possible to share the code
                                 ;; generated for each branch)
                                 rtb?)
                                (new-oper
                                 (if (not ((proc-obj-expandable? spec) env))

                                     ;; the specialized procedure does not
                                     ;; have an expansion, so just call
                                     ;; the specialized procedure

                                     (cond (std?
                                            (new-cst source env
                                              spec))
                                           (rtb?
                                            (generate-run-time-binding-test
                                             generate-spec-call))
                                           (else
                                            #f))

                                     ;; the specialized procedure has an
                                     ;; expansion so use it if "name" has
                                     ;; a standard binding or a run time
                                     ;; binding declaration

                                     (and (or std?
                                              rtb?)
                                        (let ((x
                                               ((proc-obj-expand spec)
                                                ptree
                                                oper
                                                args
                                                (if use-original-call?
                                                  generate-original-call
                                                  generate-spec-call)
                                                (and (and rtb?
                                                          use-original-call?)
                                                     (lambda ()
                                                       (gen-eq-proc source env
                                                         (new-ref
                                                           (node-source oper)
                                                           (node-env oper)
                                                           var)
                                                         proc))))))
                                          (if x
                                            (if (and rtb?
                                                     (not use-original-call?))
                                              (generate-run-time-binding-test
                                               (lambda (vars dead-end?)
                                                 (gen-call-maybe-dead-end
                                                  source
                                                  env
                                                  x
                                                  (gen-var-refs source env vars)
                                                  dead-end?)))
                                              x)
                                            (and std?
                                                 (new-cst source env
                                                   spec))))))))
                           (if new-oper
                               (begin
                                 (delete-ptree oper)
                                 (epc new-oper))
                               (epc oper)))
                         (epc oper)))
                     (epc oper))))

                ((and (cst? oper)
                      (proc-obj? (cst-val oper)))
                 (let* ((proc
                         (cst-val oper))
                        (spec
                         (specialize-proc proc args (node-env oper)))
                        (source
                         (node-source ptree))
                        (env
                         (node-env ptree))
                        (x
                         (and spec
                              (inline-primitive? (proc-obj-name spec) env)
                              ((proc-obj-expandable? spec) env)
                              ((proc-obj-expand spec)
                               ptree
                               oper
                               args
                               (lambda (vars dead-end?)
                                 (gen-call-maybe-dead-end source env
                                   (new-cst source env
                                     spec)
                                   (gen-var-refs source env vars)))
                               #f))))
                   (epc (or x oper))))

                (else
                 (epc oper)))))

    (node-children-set! ptree
      (cons new-oper
            args))

    ptree))

(define (gen-prc source env params body)
  (new-prc source env #f #f params '() #f #f body))

(define (gen-disj-multi source env nodes)
  (if (pair? (cdr nodes))
    (new-disj source env
      (car nodes)
      (gen-disj-multi source env (cdr nodes)))
    (car nodes)))

(define (gen-var-type-checks source env vars check-prims tail)

  (define (cdr-check-prims check-prims)
    (if (pair? (cdr check-prims))
        (cdr check-prims)
        check-prims))

  (define (gen-check prim-var)
    (let ((prim (car prim-var))
          (var (cdr prim-var)))
      (gen-call-prim-vars-notsafe source env prim (list var))))

  (define (conj-tail check)
    (if tail
        (new-conj source env
          check
          tail)
        check))

  (let loop1 ((vars vars)
              (check-prims check-prims)
              (rev-checks '()))
    (if (pair? vars)

        (let ((var (car vars))
              (check-prim (car check-prims)))
          (loop1 (cdr vars)
                 (cdr-check-prims check-prims)
                 (cons (cons check-prim var) rev-checks)))

        (if (pair? rev-checks)
            (let loop2 ((rev-checks (cdr rev-checks))
                        (check (conj-tail (gen-check (car rev-checks)))))
              (if (pair? rev-checks)
                  (loop2 (cdr rev-checks)
                         (new-conj source env
                                   (gen-check (car rev-checks))
                                   check))
                  check))
            (or tail
                (new-cst source env
                  #t))))))

(define (gen-temp-vars source args)
  (let loop ((args args) (rev-vars '()))
    (if (null? args)
      (reverse rev-vars)
      (loop (cdr args)
            (cons (new-temp-variable source 'temp)
                  rev-vars)))))

(define (gen-var-refs source env vars)
  (map (lambda (var)
         (new-ref source env
           var))
       vars))

(define (gen-call-prim-vars source env prim vars)
  (gen-call-prim source env
    prim
    (gen-var-refs source env vars)))

(define (gen-call-prim-vars-notsafe source env prim vars)
  (gen-call-prim-vars source (add-not-safe env) prim vars))

(define (gen-call-prim source env prim args)
  (gen-call-maybe-dead-end source env
    (new-cst source env
      (target.prim-info prim))
    args
    #f))

(define (gen-call-prim-notsafe source env prim args)
  (gen-call-prim source (add-not-safe env) prim args))

(define (gen-call-maybe-dead-end source env proc args dead-end?)
  (new-call source (add-not-inline-primitives (if dead-end? (add-dead-end-calls env) env))
    proc
    args))

(define (dead-end-calls? env)
  (declaration-value 'dead-end-calls #f #f env))

(define (add-dead-end-calls env)
  (env-declare env (list 'dead-end-calls #t)))

(define (gen-eq-proc source env arg proc)
  (gen-call-prim-notsafe source env
    **eq?-sym
    (list
     arg
     (new-cst source env
       proc))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Assignment conversion:
;; ---------------------

;; (assignment-convert lst) takes a list of parse-trees and returns a
;; list where each parse-tree has been replaced with an equivalent
;; parse-tree containing no assignments to non-global variables.  In
;; the converted parse-tree, 'box' objects are used to implement mutable
;; variables and calls to the procedures:
;;
;;   ##box
;;   ##unbox
;;   ##set-box!
;;
;; are added to create and access the boxes.

(define (assignment-convert lst)
  (map (lambda (ptree) (ac ptree '()))
       lst))

(define (ac ptree mut)

  (cond ((cst? ptree)
         ptree)

        ((ref? ptree)
         (let ((var (ref-var ptree)))
           (if (global? var)
             ptree
             (let ((x (assq var mut)))
               (if x
                 (let ((source (node-source ptree)))
                   (var-refs-set! var (ptset-remove (var-refs var) ptree))
                   (gen-call-prim-notsafe source (node-env ptree)
                     **unbox-sym
                     (list (new-ref source (node-env ptree) (cdr x)))))
                 ptree)))))

        ((set? ptree)
         (let ((var (set-var ptree))
               (source (node-source ptree))
               (val (ac (set-val ptree) mut)))
           (if (global? var)
             (begin
               (var-sets-set! var (ptset-remove (var-sets var) ptree))
               (new-set source (node-env ptree)
                 var
                 val))
             (gen-call-prim-notsafe source (node-env ptree)
               **set-box!-sym
               (list (new-ref source (node-env ptree) (cdr (assq var mut)))
                     val)))))

        ((def? ptree) ; guaranteed to be a toplevel definition
         (let ((var (def-var ptree))
               (val (ac (def-val ptree) mut)))
           (var-sets-set! var (ptset-remove (var-sets var) ptree))
           (new-def (node-source ptree) (node-env ptree)
             var
             val)))

        ((tst? ptree)
         (new-tst (node-source ptree) (node-env ptree)
           (ac (tst-pre ptree) mut)
           (ac (tst-con ptree) mut)
           (ac (tst-alt ptree) mut)))

        ((conj? ptree)
         (new-conj (node-source ptree) (node-env ptree)
           (ac (conj-pre ptree) mut)
           (ac (conj-alt ptree) mut)))

        ((disj? ptree)
         (new-disj (node-source ptree) (node-env ptree)
           (ac (disj-pre ptree) mut)
           (ac (disj-alt ptree) mut)))

        ((prc? ptree)
         (ac-proc ptree mut))

        ((app? ptree)
         (let ((oper (app-oper ptree))
               (args (app-args ptree)))
           (if (and (prc? oper) ; applying a lambda-expr is like a 'let'
                    (prc-req-and-opt-parms-only? oper)
                    (= (length (prc-parms oper)) (length args)))
             (ac-let ptree mut)
             (new-call (node-source ptree) (node-env ptree)
               (ac oper mut)
               (map (lambda (x) (ac x mut)) args)))))

        ((fut? ptree)
         (new-fut (node-source ptree) (node-env ptree)
           (ac (fut-val ptree) mut)))

        (else
         (compiler-internal-error "ac, unknown parse tree node type"))))

(define (ac-proc ptree mut)
  (let* ((mut-parms (ac-mutables (prc-parms ptree)))
         (cloned-mut-parms (clone-vars mut-parms)))

    (for-each (lambda (var) (var-sets-set! var (ptset-empty)))
              mut-parms)

    (for-each (lambda (var) (var-boxed?-set! var #t))
              cloned-mut-parms)

    (new-prc (node-source ptree) (node-env ptree)
      (prc-name ptree)
      (prc-c-name ptree)
      (prc-parms ptree)
      (prc-opts ptree)
      (prc-keys ptree)
      (prc-rest? ptree)
      (new-let ptree
               ptree
               cloned-mut-parms
               (map (lambda (var)
                      (gen-call-prim-notsafe (var-source var) (node-env ptree)
                        **box-sym
                        (list (new-ref (var-source var)
                                       (node-env ptree)
                                       var))))
                    mut-parms)
               (ac (prc-body ptree)
                   (append (pair-up mut-parms cloned-mut-parms) mut))))))

(define (ac-let ptree mut)
  (let* ((proc (app-oper ptree))
         (vals (app-args ptree))
         (vars (prc-parms proc))
         (vals-fv (varset-union-multi (map bound-free-variables vals)))
         (mut-parms (ac-mutables vars))
         (cloned-mut-parms (clone-vars mut-parms))
         (mut (append (pair-up mut-parms cloned-mut-parms) mut)))

    (for-each (lambda (var) (var-sets-set! var (ptset-empty)))
              mut-parms)

    (for-each (lambda (var) (var-boxed?-set! var #t))
              cloned-mut-parms)

    (let loop ((l1 vars)
               (l2 vals)
               (new-vars '())
               (new-vals '())
               (new-body (ac (prc-body proc) mut)))
      (if (null? l1)

        (new-let ptree proc (reverse new-vars) (reverse new-vals) new-body)

        (let ((var (car l1))
              (val (car l2)))

          (if (memq var mut-parms)

            (let ((src (node-source val))
                  (env (node-env val))
                  (var* (cdr (assq var mut))))

              (if (varset-member? var vals-fv)

                (loop (cdr l1)
                      (cdr l2)
                      (cons var* new-vars)
                      (cons (gen-call-prim-notsafe src env
                              **box-sym
                              (list (new-cst src env void-object)))
                            new-vals)
                      (new-seq src env
                        (gen-call-prim-notsafe src env
                          **set-box!-sym
                          (list (new-ref src env var*)
                                (ac val mut)))
                        new-body))

                (loop (cdr l1)
                      (cdr l2)
                      (cons var* new-vars)
                      (cons (gen-call-prim-notsafe src env
                              **box-sym
                              (list (ac val mut)))
                            new-vals)
                      new-body)))

            (loop (cdr l1)
                  (cdr l2)
                  (cons var new-vars)
                  (cons (ac val mut) new-vals)
                  new-body)))))))


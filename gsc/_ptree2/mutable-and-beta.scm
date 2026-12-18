(define (ac-mutables lst)
  (keep mutable? lst))

(define (clone-vars vars)
  (map (lambda (var)
         (let ((cloned-var
                (make-var (var-name var)
                          #t
                          (ptset-empty)
                          (ptset-empty)
                          (var-source var)
                          (var-temp? var))))
           (var-boxed?-set! cloned-var (var-boxed? var))
           cloned-var))
       vars))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Removal of dead definitions:
;; ---------------------------

;; (remove-dead-definitions ptrees) takes a list of parse-trees and
;; removes all top-level definitions that are not live.  The liveness of
;; top-level definitions is related to the liveness of global variables.
;;
;; For a top-level expression expr that is not a global variable
;; definition, the free variables of expr are live global variables.
;;
;; A top-level definition (define var expr) is live iff at that
;; definition the declaration (optimize-dead-definitions var) is not in
;; effect or, the global variable var is live and there isn't a top-level
;; definition of var later in the program or there is a set! of var in
;; a live part of the program.  If the definition is live then var and
;; the free variables of expr are live global variables.

(define (remove-dead-definitions ptrees)

  (define (mutated-globals ptree)
    ;; returns set of all mutated global variables in ptree
    (let ((mg (varset-union-multi
               (map mutated-globals
                    (node-children ptree)))))
      (if (set? ptree)
          (let ((var (set-var ptree)))
            (if (global? var)
                (varset-adjoin mg var)
                mg))
          mg)))

  (define (dead-defs-fixpoint live mutated possibly-dead-defs)
    (let loop ((rev-lst (reverse possibly-dead-defs))
               (live live)
               (mutated mutated)
               (remaining-possibly-dead-defs '())
               (changed? #f))
      (if (pair? rev-lst)
          (let* ((x (car rev-lst))
                 (defined-later? (car x))
                 (ptree (cdr x))
                 (var (def-var ptree)))
            (if (and (varset-member? var live)
                     (or (not defined-later?)
                         (varset-member? var mutated)))
                (loop (cdr rev-lst)
                      (varset-union live (free-variables ptree))
                      (varset-union mutated (mutated-globals ptree))
                      remaining-possibly-dead-defs
                      #t)
                (loop (cdr rev-lst)
                      live
                      mutated
                      (cons x remaining-possibly-dead-defs)
                      changed?)))
          (if changed?
              ;; repeat when set of remaining-possibly-dead-defs changed
              (dead-defs-fixpoint live
                                  mutated
                                  remaining-possibly-dead-defs)
              ;; remaining-possibly-dead-defs are really dead
              (list->ptset (map cdr remaining-possibly-dead-defs))))))

  (define (dead-defs)
    (let loop ((rev-lst (reverse ptrees)) ;; visit definitions in reverse order
               (later-defs (varset-empty))
               (live (varset-empty))
               (mutated (varset-empty))
               (possibly-dead-defs '()))
      (if (pair? rev-lst)
          (let ((ptree (car rev-lst)))
            (if (def? ptree)
                (let* ((var
                        (def-var ptree))
                       (defined-later?
                         (varset-member? var later-defs))
                       (certainly-live-def?
                        (or
                         ;; this definition isn't marked for optimization
                         (not (optimize-dead-definitions?
                               (var-name var)
                               (node-env ptree)))
                         ;; statically verified zero-gc procedures must always be audited
                         (let ((val (def-val ptree)))
                           (and (prc? val)
                                (zero-gc? (node-env val))))
                         ;; var certainly live and no following def of this var
                         (and (varset-member? var live)
                              (not defined-later?)))))
                  (if certainly-live-def?
                      (loop (cdr rev-lst)
                            (varset-adjoin later-defs var)
                            (varset-union live (free-variables ptree))
                            (varset-union mutated (mutated-globals ptree))
                            possibly-dead-defs)
                      (loop (cdr rev-lst)
                            (varset-adjoin later-defs var)
                            live
                            mutated
                            (cons (cons defined-later? ptree)
                                  possibly-dead-defs))))
                (loop (cdr rev-lst)
                      later-defs
                      (varset-union live (free-variables ptree))
                      (varset-union mutated (mutated-globals ptree))
                      possibly-dead-defs)))
          (dead-defs-fixpoint live
                              mutated
                              possibly-dead-defs))))

  (let ((dead (dead-defs)))
    (if (ptset-empty? dead)

        ;; no defs to remove so return the same list of parse trees...
        ;; (allows using eq? on resulting list)
        ptrees

        (keep (lambda (ptree)
                (if (ptset-member? ptree dead)
                    (begin
                      (delete-ptree ptree)
                      #f)
                    #t))
              ptrees))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Beta-reduction:
;; --------------

;; (beta-reduce ptrees) takes a list of parse-trees and transforms
;; each parse-tree with the following transformations:
;;
;;  - constant propagation
;;  - copy propagation
;;  - useless variable elimination
;;
;; It is assumed that the parse-trees have already been assignment-converted.

(define beta-reduce #f);***************

(set! beta-reduce (lambda (ptrees)

  (define (vars-with-duplicates->varset vars);********brad avoids this because list->set removes duplicates
    (let loop ((set (varset-empty)) (lst vars))
      (if (pair? lst)
        (loop (varset-adjoin set (car lst)) (cdr lst))
        set)))

  (define (transform-defs-in-dependency-order! ptrees)
    (let* ((defs
            (keep def? ptrees))
           (defined-vars
            (vars-with-duplicates->varset (map def-var (reverse defs))))
           (depgraph
            (map (lambda (var)
                   (make-gnode var
                               (varset-union-multi
                                (map (lambda (def)
                                       (varset-intersection
                                        defined-vars
                                        (free-variables (def-val def))))
                                     (keep def?
                                           (ptset->list (var-sets var)))))))
                 (varset->list defined-vars)))
           (order
            (topological-sort
             (transitive-closure depgraph))))
      (for-each
       (lambda (vars)
         (for-each
          (lambda (var)
            (for-each
             (lambda (def)
               (node-children-set!
                def
                (list (br (def-val def) '() 'need #f))))
             (keep def? (ptset->list (var-sets var)))))
          (varset->list vars)))
       order)))

  (define (transform-non-defs-from-top-to-bottom ptrees)
    (let loop ((lst1 ptrees) (lst2 '()))
      (if (pair? lst1)
        (let ((ptree (car lst1)))
          (loop (cdr lst1)
                (cons (if (def? ptree)
                          ptree
                          (br ptree '() 'need #f))
                      lst2)))
        (reverse lst2))))

  (define (remove-non-core-ptrees ptrees)
    (let loop ((lst1 ptrees) (lst2 '()))
      (if (pair? lst1)
        (let ((ptree (car lst1)))
          (loop (cdr lst1)
                (if (core? (node-env ptree))
                    (cons ptree
                          lst2)
                    lst2)))
        (reverse lst2))))

  (transform-defs-in-dependency-order! ptrees)

  (remove-non-core-ptrees
   (transform-non-defs-from-top-to-bottom ptrees)))
)

(define (br ptree substs reason expansion-limit)

  (cond ((cst? ptree)
         (new-cst (node-source ptree) (node-env ptree)
           (cst-val ptree)))

        ((ref? ptree)
         (let ((var (ref-var ptree)))
           (var-refs-set! var (ptset-remove (var-refs var) ptree))
           (let ((new-var (var-subst var substs)))
             (let ((x (var-to-val new-var substs)))
               (if (and x (or (cst? x) (ref? x)))
                 (clone-ptree x)
                 (new-ref (node-source ptree) (node-env ptree)
                   new-var))))))

        ((set? ptree) ;; variable guaranteed to be a global variable
         (let ((var (set-var ptree))
               (val (br (set-val ptree) substs 'need expansion-limit)))
           (var-sets-set! var (ptset-remove (var-sets var) ptree))
           (new-set (node-source ptree) (node-env ptree)
             var
             val)))


        ((tst? ptree)
         (let ((con-alt-equiv?
                (br-equiv? reason (tst-con ptree) (tst-alt ptree))))
           (br-float-let
            substs
            reason
            expansion-limit
            (tst-pre ptree)
            (if con-alt-equiv? 'side 'pred)
            (lambda (pre)
              (if con-alt-equiv?

                  (begin
                    (delete-ptree (tst-alt ptree))
                    (let ((con
                           (br (tst-con ptree) substs reason expansion-limit)))
                      (if (side-effects-impossible? pre)
                          (begin
                            (delete-ptree pre)
                            con)
                          (new-seq (node-source ptree) (node-env ptree)
                            pre
                            con))))

                  (let ((pre-truthiness (known-truthiness? pre)))
                    (if pre-truthiness

                        (let ((sei? (side-effects-impossible? pre)))
                          (if sei? (delete-ptree pre))
                          (let ((con-or-alt
                                 (if (eq? pre-truthiness 'false)
                                     (begin
                                       (delete-ptree (tst-con ptree))
                                       (br (tst-alt ptree) substs reason expansion-limit))
                                     (begin
                                       (delete-ptree (tst-alt ptree))
                                       (br (tst-con ptree) substs reason expansion-limit)))))
                            (if sei?
                                con-or-alt
                                (new-seq (node-source ptree) (node-env ptree)
                                  pre
                                  con-or-alt))))

                        (let* ((con
                                (br (tst-con ptree) substs reason expansion-limit))
                               (alt
                                (br (tst-alt ptree) substs reason expansion-limit)))
                          (new-tst (node-source ptree) (node-env ptree)
                            pre
                            con
                            alt)))))))))

        ((conj? ptree)
         (br-float-let
          substs
          reason
          expansion-limit
          (conj-pre ptree)
          reason
          (lambda (pre)
            (let ((pre-truthiness (known-truthiness? pre)))

              (cond ((eq? pre-truthiness 'false)
                     ;; (and X Y) => X when X returns #f
                     (delete-ptree (conj-alt ptree))
                     pre)

                    ((eq? pre-truthiness 'true)
                     (let ((sei? (side-effects-impossible? pre)))
                       (if sei? (delete-ptree pre))
                       (let ((alt
                              (br (conj-alt ptree) substs reason expansion-limit)))
                         (if sei?
                             ;; (and X Y) => Y when X returns non-#f and it
                             ;; is side-effect free
                             alt
                             ;; (and X Y) => (begin X Y) when X returns non-#f
                             ;; and it has side-effects
                             (new-seq (node-source ptree) (node-env ptree)
                               pre
                               alt)))))

                    (else
                     (let* ((alt (br (conj-alt ptree) substs reason expansion-limit))
                            (alt-truthiness (known-truthiness? alt)))

                       (cond ((eq? alt-truthiness 'false)
                              (if (side-effects-impossible? pre)
                                  (begin
                                    ;; (and X Y) => Y when Y returns #f and
                                    ;; X is side-effect free
                                    ;; (assumes a unique false object)
                                    (delete-ptree pre)
                                    alt)
                                  (begin
                                    ;; (and X Y) => (begin X Y) when Y returns
                                    ;; #f and X has side-effects
                                    ;; (assumes a unique false object)
                                    (new-seq (node-source ptree) (node-env ptree)
                                      pre
                                      alt))))

                             ((and (eq? alt-truthiness 'true)
                                   (eq? reason 'pred)
                                   (side-effects-impossible? alt))
                              ;; (if (and X Y) ...) => (if X ...) when Y
                              ;; returns non-#f and Y is side-effect free
                              (delete-ptree alt)
                              pre)

                             (else
                              (br-combine-conj ptree reason pre alt))))))))))

        ((disj? ptree)
         (br-float-let
          substs
          reason
          expansion-limit
          (disj-pre ptree)
          reason
          (lambda (pre)
            (let ((pre-truthiness (known-truthiness? pre)))

              (cond ((eq? pre-truthiness 'true)
                     ;; (or X Y) => X when X returns non-#f
                     (delete-ptree (disj-alt ptree))
                     pre)

                    ((eq? pre-truthiness 'false)
                     (let ((sei? (side-effects-impossible? pre)))
                       (if sei? (delete-ptree pre))
                       (let ((alt
                              (br (disj-alt ptree) substs reason expansion-limit)))
                         (if sei?
                             ;; (or X Y) => Y when X returns #f and X is
                             ;; side-effect free
                             alt
                             ;; (or X Y) => (begin X Y) when X returns #f and
                             ;; X has side-effects
                             (new-seq (node-source ptree) (node-env ptree)
                               pre
                               alt)))))

                    (else
                     (let* ((alt (br (disj-alt ptree) substs reason expansion-limit))
                            (alt-truthiness (known-truthiness? alt))
                            (sei? (side-effects-impossible? alt)))

                       (cond ((and sei?
                                   (eq? alt-truthiness 'false))
                              ;; (or X Y) => X when Y returns #f and Y is
                              ;; side-effect free
                              ;; (assumes a unique false object)
                              (delete-ptree alt)
                              pre)

                             ((and sei?
                                   (eq? alt-truthiness 'true)
                                   (eq? reason 'pred))
                              ;; (if (or X Y) ...) => (if (begin X Y) ...) when
                              ;; Y returns non-#f and Y is side-effect free
                              (new-seq (node-source ptree) (node-env ptree)
                                pre
                                alt))

                             (else
                              ;; TODO: combine disjunctions
                              (new-disj (node-source ptree) (node-env ptree)
                                pre
                                alt))))))))))

        ((prc? ptree)
         (new-prc (node-source ptree) (node-env ptree)
           (prc-name ptree)
           (prc-c-name ptree)
           (prc-parms ptree)
           (prc-opts ptree)
           (prc-keys ptree)
           (prc-rest? ptree)
           (br (prc-body ptree) substs 'need expansion-limit)))

        ((br-let? ptree)
         (br-let ptree substs reason expansion-limit))

        ((app? ptree)
         (let ((oper (app-oper ptree))
               (args (app-args ptree)))
           (if (or (cst? oper) (ref? oper))
             (let ((br-oper (br oper substs 'need expansion-limit)))
               ;; at this point (or (cst? br-oper) (ref? br-oper))
               (or (br-app-inline ptree br-oper args substs reason expansion-limit)
                   (br-app-simplify ptree br-oper args substs reason expansion-limit)))
             (br-app ptree oper args substs reason expansion-limit))))

        ((fut? ptree)
         (new-fut (node-source ptree) (node-env ptree)
           (br (fut-val ptree) substs 'need expansion-limit)))

        (else
         (compiler-internal-error "br, unknown parse tree node type"))))

(define (br-combine-conj ptree reason pre alt)

  (define (conj pre alt tail)
    (combine pre (combine alt tail)))

  (define (combine ptree tail)
    (and tail
         (cond ((conj? ptree)
                (conj (conj-pre ptree) (conj-alt ptree) tail))
               ((app? ptree)
                (let* ((proc (app->specialized-proc ptree))
                       (proc1
                        (cond ((or (eq? proc **fixnum?-proc-obj)
                                   (eq? proc **fixnums?-proc-obj))
                               **fixnum?-proc-obj)
                              ((or (eq? proc **flonum?-proc-obj)
                                   (eq? proc **flonums?-proc-obj))
                               **flonum?-proc-obj)
                              ((or (eq? proc **iflonum?-proc-obj)
                                   (eq? proc **iflonums?-proc-obj))
                               **iflonum?-proc-obj)
                              (else
                               #f))))
                  (and proc1
                       (or (eq? (car tail) #f)
                           (eq? (car tail) proc1))
                       (cons proc1
                             (append (app-args ptree) (cdr tail))))))
               (else
                #f))))

  (let ((x (and (eq? reason 'pred) (conj pre alt '(#f)))))
    (if (and x
             (= (length (cdr x)) 2) ;; must have 2 tests
             (every? (lambda (arg)
                       (or (cst? arg) (ref? arg) (prc? arg)))
                     (cddr x))) ;; only first can have side-effects or be unsafe

        (new-call (node-source ptree) (node-env ptree)
          (new-cst (node-source ptree) (node-env ptree)
            (cond ((eq? (car x) **flonum?-proc-obj)
                   **flonums?-proc-obj)
                  ((eq? (car x) **iflonum?-proc-obj)
                   **iflonums?-proc-obj)
                  (else
                   **fixnums?-proc-obj)))
          (cdr x))

        (new-conj (node-source ptree) (node-env ptree)
          pre
          alt))))

(define use-float-let? #f)
(set! use-float-let? #t)

(define (br-float-let substs outer-reason expansion-limit ptree reason inner)
  (let ((reduced-ptree (br ptree substs reason expansion-limit)))
    (if (and use-float-let? (br-let? reduced-ptree))

        (let* ((proc
                (app-oper reduced-ptree))
               (body
                (prc-body proc))
               (new-body
                (br-float-let substs
                              outer-reason
                              expansion-limit
                              body
                              reason
                              inner)))
          (new-call (node-source reduced-ptree) (node-env reduced-ptree)
            (new-prc (node-source proc) (node-env proc)
              (prc-name proc)
              (prc-c-name proc)
              (prc-parms proc)
              (prc-opts proc)
              (prc-keys proc)
              (prc-rest? proc)
              new-body)
            (app-args reduced-ptree)))

        (inner reduced-ptree))))

(define (br-equiv? reason ptree1 ptree2)
  (if (eq? reason 'pred)

      (let ((truthiness1 (known-truthiness? ptree1)))
        (and truthiness1
             (let ((truthiness2 (known-truthiness? ptree2)))
               (and (eq? truthiness1 truthiness2)
                    (side-effects-impossible? ptree1)
                    (side-effects-impossible? ptree2)))))

      ;; TODO: check that ptree1 and ptree2 have equivalent behaviour
      #f))

(define (known-truthiness? ptree)
  (cond ((cst? ptree)
         (if (false-object? (cst-val ptree))
             'false
             'true))
        ((tst? ptree)
         (let ((con-truthiness (known-truthiness? (tst-con ptree))))
           (and con-truthiness
                (let ((alt-truthiness (known-truthiness? (tst-alt ptree))))
                  (and (eq? con-truthiness alt-truthiness)
                       con-truthiness)))))
        ((prc? ptree)
         'true)
        ((br-let? ptree)
         (known-truthiness? (prc-body (app-oper ptree))))
        (else
         #f)))

(define (var-subst var substs)
  (if (null? substs)
    var
    (let ((couple (car substs)))
      (if (eq? (car couple) var)
        (if (ref? (cdr couple))
          (var-subst (ref-var (cdr couple)) (cdr substs))
          var)
        (var-subst var (cdr substs))))))

(define (var-to-val var substs)
  (if (global? var)
    (global-single-def var)
    (let ((x (assq var substs)))
      (if x (cdr x) #f))))

(define (br-let? ptree)
  (and (app? ptree)
       (let ((oper (app-oper ptree))
             (args (app-args ptree)))
         (and (prc? oper) ; applying a lambda-expr is like a 'let'
              (prc-req-and-opt-parms-only? oper)
              (= (length (prc-parms oper)) (length args))))))

(define (br-app ptree oper args substs reason expansion-limit)

  (if (and (br-let? oper)
           (let ((body (prc-body (app-oper oper))))
             (or (cst? body)
                 (and (ref? body)
                      (or (bound? (ref-var body))
                          (global-singly-bound? body))))))

      ;; let-floating transformation when the code is of the
      ;; form:
      ;;
      ;; ((let (...) var) E1 E2) -> (let (...) (var E1 E2))

      (let ((proc (app-oper oper)))
        (br (new-call (node-source oper) (node-env oper)
              (new-prc (node-source proc) (node-env proc)
                (prc-name proc)
                (prc-c-name proc)
                (prc-parms proc)
                (prc-opts proc)
                (prc-keys proc)
                (prc-rest? proc)
                (new-call (node-source ptree) (node-env ptree)
                  (prc-body proc)
                  args))
              (app-args oper))
            substs
            reason
            expansion-limit))

      (let ((call
             (new-call (node-source ptree) (node-env ptree)
               (br oper substs 'need expansion-limit)
               (map (lambda (arg) (br arg substs 'need expansion-limit))
                    args))))
        (if (br-let? call)
            (br-let call substs reason expansion-limit)
            call))))

(define (br-let ptree substs reason expansion-limit)
  (let* ((proc
          (app-oper ptree))
         (vals
          (app-args ptree))
         (vars
          (prc-parms proc))
         (vars-varset
          (list->varset vars))
         (var-val-map
          (pair-up vars vals))
         (new-substs
          (br-extend-substs vars vals substs))
         (br-vals
          (map (lambda (x) (br x new-substs 'need expansion-limit)) vals))
         (new-substs2
          (br-extend-substs vars br-vals substs))
         (new-body
          (br (prc-body proc) new-substs2 reason expansion-limit)))

    (define (var->val var) (cdr (assq var var-val-map)))

    (define (reachable-vars-from starting-point)
      (let loop ((old-reachable-vars
                  (varset-empty))
                 (reachable-vars
                  (varset-intersection
                   vars-varset
                   starting-point)))
        (if (varset-equal? reachable-vars old-reachable-vars)
          reachable-vars
          (loop reachable-vars
                (varset-union-multi
                 (cons reachable-vars
                       (map (lambda (var)
                              (varset-intersection
                               vars-varset
                               (bound-free-variables (var->val var))))
                            (varset->list
                             (varset-difference reachable-vars
                                                old-reachable-vars)))))))))

    ; remove useless bindings

    (let ((reachable-vars
           (reachable-vars-from
            (varset-union-multi
             (cons (bound-free-variables new-body)
                   (map (lambda (br-val)
                          (if (prc? br-val)
                            (varset-empty) ; reachable only if called
                            (bound-free-variables br-val)))
                        br-vals))))))
      (let loop ((l1 vars)
                 (l2 br-vals)
                 (new-vars '())
                 (new-vals '()))
        (if (null? l1)
          (new-let ptree
                   proc
                   (reverse new-vars)
                   (reverse new-vals)
                   new-body)
          (let ((var (car l1))
                (br-val (car l2)))
            (if (and (not (varset-member? var reachable-vars))
                     (side-effects-impossible? br-val))
              (begin
                (delete-ptree br-val)
                (loop (cdr l1)
                      (cdr l2)
                      new-vars
                      new-vals))
              (loop (cdr l1)
                    (cdr l2)
                    (cons var new-vars)
                    (cons br-val new-vals)))))))))


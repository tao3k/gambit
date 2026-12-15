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


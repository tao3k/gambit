(define (##cte-process-namespace parent-cte src)
  (##check-namespace src)
  (let ((forms (##cdr (##desourcify src))))
    (let loop ((cte parent-cte) (forms forms))
      (if (##pair? forms)
          (let ((form (##car forms)))
            (loop (##cte-add-namespace
                   cte
                   (##car form)
                   (##map (lambda (x)
                            (if (##symbol? x)
                                (##cons x x)
                                (##cons (##car x) (##cadr x))))
                          (##cdr form)))
                  (##cdr forms)))
          cte))))

(define (##cte-get-top-cte cte)
  (if (##cte-top? cte)
      cte
      (##cte-get-top-cte (##cte-parent-cte cte))))

(define (##cte-mutate-top-cte! cte proc)
  (let ((top-cte (##cte-get-top-cte cte)))
    (##cte-top-cte-set! top-cte (proc (##cte-top-cte top-cte)))))

(define (##make-top-cte)
  (let ((top-cte (##cte-top #f)))
    (##cte-top-cte-set! top-cte top-cte)
    top-cte))

(define (##top-cte-add-macro! top-cte name def)
  ;; Store dynamically added top-level macros in a single hash-table node
  ;; spliced before the built-in macro tail rather than relinking the entire
  ;; CTE chain per macro. Relinking on every define-macro caused O(N^2)
  ;; permanent CTE retention across macro expander code nodes (e.g. >6M live
  ;; CTE vectors / ~250 MiB live when including ~~lib/_gambit#.scm).
  (let* ((cte (##cte-top-cte top-cte))
         (global-name (##cte-global-macro-name cte name)))
    (let loop ((prev-cte top-cte) (cte cte))
      (cond ((##cte-macro-table? cte)
             (##cte-macro-table-set! (##cte-macro-table-table cte) global-name def))
            ((or (##cte-top? cte) (##cte-macro? cte))
             (let ((tbl (##cte-macro-table-make)))
               (##cte-macro-table-set! tbl global-name def)
               (##cte-parent-cte-set! prev-cte (##cte-macro-table cte tbl))))
            (else
             (loop cte (##cte-parent-cte cte)))))))

(define (##top-cte-add-macro-no-dups! top-cte name def)

  ;; this could be implemented as (##top-cte-add-macro! top-cte name def)
  ;; but we know that top-cte has no duplicates so just add the macro
  ;; at the tail with a mutation thus avoiding the allocation that
  ;; would be caused by a relinking

  (let* ((cte (##cte-top-cte top-cte))
         (global-name (##cte-global-macro-name cte name)))
    (let loop ((prev-cte top-cte) (cte cte))
      (if (##cte-top? cte)
          (##cte-parent-cte-set! prev-cte (##cte-macro cte global-name def))
          (loop cte (##cte-parent-cte cte))))))

(define (##top-cte-process-declare! top-cte src)
  (##cte-mutate-top-cte!
   top-cte
   (lambda (cte) (##cte-process-declare cte src))))

(define (##top-cte-process-namespace! top-cte src)
  (##cte-mutate-top-cte!
   top-cte
   (lambda (cte) (##cte-process-namespace cte src))))

(define (##top-cte-clone top-cte)
  (let ((new-top-cte (##cte-top #f)))

    (define (clone cte)
      (cond ((##cte-top? cte)
             new-top-cte)
            ((##cte-macro-table? cte)
             (##cte-macro-table (clone (##cte-parent-cte cte))
                                (##cte-macro-table-copy (##cte-macro-table-table cte))))
            (else
             (##cte-relink cte (clone (##cte-parent-cte cte))))))

    (##cte-top-cte-set! new-top-cte (clone (##cte-top-cte top-cte)))
    new-top-cte))

(include "#.scm")

(define (sorted table)
  (list-sort (lambda (x y) (string<? (symbol->string (car x))
                                     (symbol->string (car y))))
             (table->list table)))

(define t1 (list->table '((a . 1) (b . 2))))
(define t2 (list->table '((b . 3) (c . 4))))

(test-equal '((a . 1) (b . 2) (c . 4)) (sorted (table-merge t1 t2)))
(test-equal '((a . 1) (b . 3) (c . 4)) (sorted (table-merge t1 t2 #t)))

;; table-merge doesn't change its arguments

(test-equal '((a . 1) (b . 2)) (sorted t1))
(test-equal '((b . 3) (c . 4)) (sorted t2))

(test-eq t1 (table-merge! t1 t2))
(test-equal '((a . 1) (b . 2) (c . 4)) (sorted t1))
(test-eq t1 (table-merge! t1 t2 #t))
(test-equal '((a . 1) (b . 3) (c . 4)) (sorted t1))

(test-error-tail type-exception? (table-merge #f t2))
(test-error-tail type-exception? (table-merge t1 #f))
(test-error-tail type-exception? (table-merge! #f t2))
(test-error-tail type-exception? (table-merge! t1 #f))

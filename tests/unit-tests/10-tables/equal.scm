(include "#.scm")

;; tables are equal? when they have the same keys and equal? values

(define (tbl . lst) (list->table lst))

(define (check expected t1 t2)
  (test-eq expected (equal? t1 t2))
  (test-eq expected (equal? t2 t1)))

(check #t (tbl) (tbl))
(check #t (tbl '(a . 1)) (tbl '(a . 1)))
(check #t (tbl '(a . 1) '(b . 2)) (tbl '(b . 2) '(a . 1)))
(check #t (tbl '("x" . (1 2))) (tbl '("x" . (1 2))))
(check #f (tbl '(a . 1)) (tbl))
(check #f (tbl '(a . 1)) (tbl '(a . 2)))
(check #f (tbl '(a . 1)) (tbl '(b . 1)))
(check #t (tbl (cons 'a (tbl '(b . 1)))) (tbl (cons 'a (tbl '(b . 1)))))
(check #f (tbl (cons 'a (tbl '(b . 1)))) (tbl (cons 'a (tbl '(b . 2)))))

(let ((t (tbl '(a . 1) '("b" . 2))))
  (check #t t (table-copy t)))

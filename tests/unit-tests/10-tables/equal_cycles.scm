(include "#.scm")

;; equal? terminates on cyclic objects, also when the cycles go through tables

(define (check expected x y)
  (test-eq expected (equal? x y))
  (test-eq expected (equal? y x)))

(define (ring n)
  (let ((lst (iota n)))
    (set-cdr! (last-pair lst) lst)
    lst))

(define (knot x)
  (let ((v (vector x #f)))
    (vector-set! v 1 v)
    v))

(define (cyclic-table x)
  (let ((t (make-table)))
    (table-set! t 'self t)
    (table-set! t 'x x)
    t))

(check #t (ring 3) (ring 3))
(check #f (ring 3) (ring 4))
(check #t (ring 5000) (ring 5000))
(check #t (knot "a") (knot "a"))
(check #f (knot "a") (knot "b"))
(check #t (cyclic-table '(1 2)) (cyclic-table '(1 2)))
(check #f (cyclic-table '(1 2)) (cyclic-table '(1 3)))

(let ((t1 (make-table))
      (t2 (make-table)))
  (table-set! t1 'other t2)
  (table-set! t2 'other t1)
  (check #t t1 t2))

(check #t (cyclic-table (ring 2000)) (cyclic-table (ring 2000)))
(check #f (cyclic-table (ring 2000)) (cyclic-table (ring 2001)))

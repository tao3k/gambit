(include "#.scm")

;; objects that are equal? must have the same equal?-hash

(define-type point id: 0B7A3B5E-3C5C-4E57-9E7B-52D5C0D3A1F4 x y)
(define-type opaque-point x y)

(define (objects)
  (list 1 -1 1.5 -0. 1/3 1+2i (expt 3 100) #\a #t #f '() (string #\a #\b)
        'symbol keyword: (list 1 (list 2 "x")) (cons 1 2)
        (vector) (vector 1 (vector 2 "x"))
        (box (list 1)) (make-point 1 (list "x"))
        (u8vector) (u8vector 1 2 3) (u16vector 1 2) (f64vector 1. 2.)
        (make-table) (list->table '((a . 1)))))

(for-each
 (lambda (obj1 obj2)
   (test-assert (equal? obj1 obj2))
   (test-assert (fixnum? (equal?-hash obj1)))
   (test-eqv (equal?-hash obj1) (equal?-hash obj2)))
 (objects)
 (objects))

(define p (make-opaque-point 1 2))
(test-eqv (equal?-hash p) (equal?-hash p))

;; the hash depends on the content

(test-assert (not (eqv? (equal?-hash '(1 2)) (equal?-hash '(1 3)))))
(test-assert (not (eqv? (equal?-hash '#(1 2)) (equal?-hash '#(1 3)))))
(test-assert (not (eqv? (equal?-hash "ab") (equal?-hash "ac"))))
(test-assert (not (eqv? (equal?-hash '#u8(1 2)) (equal?-hash '#u8(1 3)))))
(test-assert (not (eqv? (equal?-hash (make-point 1 2))
                        (equal?-hash (make-point 1 3)))))

;; it terminates on cycles

(define cycle (list 1 2))
(set-cdr! (cdr cycle) cycle)
(test-assert (fixnum? (equal?-hash cycle)))

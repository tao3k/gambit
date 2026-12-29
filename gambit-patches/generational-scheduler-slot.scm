;; Compile this test with the same unchecked stores as _thread.c. A
;; thread-specific slot in a small thread might share its header page.
;; Offset 1024 is at least 4096 bytes on all supported word sizes.
(declare (standard-bindings) (extended-bindings) (block))
(define-type anchor x)
(define tag (##structure-type (make-anchor #f)))
(define owner (##still-copy (##make-structure tag 1025)))

(define (install! n)
  (##unchecked-structure-set! owner (cons n n) 1024 #f #f))

(define (churn)
  (let loop ((i 0))
    (if (< i 42000)
        (let ((v (make-vector 32 i)))
          (loop (+ 1 (vector-ref v 1)))))))

;; The only old-to-young reference is the slot on the later page.
(##gc)
(do ((n 0 (+ n 1))) ((= n 8))
  (install! n)
  (churn)
  (let ((p (##unchecked-structure-ref owner 1024 #f #f)))
    (if (not (and (pair? p) (eqv? (car p) n) (eqv? (cdr p) n)))
        (error "lost still structure slot" n))))
(##gc)

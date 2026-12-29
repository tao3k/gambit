;;; Run with -:m8M,h24M. Keep the chain rooted until the handler runs.
(declare (standard-bindings) (extended-bindings))
(define chain '())

(define (retain! n)
  (let loop ((i 0))
    (if (< i n)
        (begin (set! chain (cons i chain)) (loop (+ i 1))))))

(define (check-overflow allocate!)
  (with-exception-catcher
   (lambda (e)
     (set! chain '())
     (if (not (heap-overflow-exception? e)) (raise e)))
   (lambda ()
     (allocate!)
     (error "expected heap overflow")))
  (##gc)
  (retain! 10000)
  (##gc)
  (if (not (= 10000 (length chain))) (error "bad chain after recovery"))
  (set! chain '()))

(check-overflow (lambda () (retain! 3000000)))
(check-overflow (lambda () (set! chain (make-vector 8000000 #f))))
(check-overflow (lambda () (retain! 3000000)))
(display "bounded heap recovery passed\n")

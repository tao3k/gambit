(include "#.scm")

;; Regression test for rest-parameter and keyword+rest handlers when
;; ___heap_limit triggers GC with > ___MSECTION_FUDGE/3 remaining arguments
;; (previously overflowed the heap msection fudge area into the opposite
;; local-nursery half or adjacent msection).

(define (rest-collect a b . rest)
  (cons (+ a b) rest))

(define (kw-rest-collect a #!key (k 7) #!rest rest)
  (cons (+ a k) rest))

(define (make-closure-rest-collect bias scale)
  (lambda (a b . rest)
    (cons (+ bias (* scale (+ a b))) rest)))

(define (make-iota n)
  (let loop ((i (- n 1)) (acc '()))
    (if (< i 0) acc (loop (- i 1) (cons i acc)))))

(define (verify-seq lst expected-len)
  (let loop ((cur lst) (i 0))
    (if (null? cur)
        (= i expected-len)
        (and (pair? cur)
             (= (car cur) i)
             (loop (cdr cur) (+ i 1))))))

(let ((args-6000 (make-iota 6000))
      (strs-4001 (cons "[a " (let loop ((i 0) (acc '()))
                              (if (= i 4000) acc
                                  (loop (+ i 1) (cons (if (even? i) "x" " ") acc)))))))
  ;; Sweep nursery occupancy across every phase so ___heap_limit fires at
  ;; varying remaining argument counts (including i > 2731 pairs > fudge).
  (let loop ((round 0))
    (when (< round 40)
      ;; Allocate variable churn to shift ___hp relative to heap_limit.
      (let ((churn (make-vector (+ 500 (* round 317)) round)))
        (let ((r1 (apply rest-collect 10 20 args-6000)))
          (test-equal 30 (car r1))
          (test-assert (verify-seq (cdr r1) 6000)))
        (let* ((clo (make-closure-rest-collect round 3))
               (rc (apply clo 10 20 args-6000)))
          (test-equal (+ round 90) (car rc))
          (test-assert (verify-seq (cdr rc) 6000)))
        (let ((r2 (apply kw-rest-collect 10 k: 5 args-6000)))
          (test-equal 15 (car r2))
          (test-assert (verify-seq (cdr r2) 6000)))
        (let ((s (apply string-append strs-4001)))
          (test-equal 4003 (string-length s))
          (test-equal #\[ (string-ref s 0))
          (test-equal #\space (string-ref s 3))
          (test-equal #\x (string-ref s 4)))
        (test-equal round (vector-ref churn 0)))
      (loop (+ round 1)))))

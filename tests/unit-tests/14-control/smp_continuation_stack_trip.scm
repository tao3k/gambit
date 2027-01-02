(include "#.scm")

;; SMP regression test for remote stack_trip nudges racing with stack_msection
;; relocation during heavy continuation capture/return (ctak).

(define (ctak x y z)
  (call-with-current-continuation
   (lambda (k) (ctak-aux k x y z))))

(define (ctak-aux k x y z)
  (if (not (< y x))
      (k z)
      (call-with-current-continuation
       (lambda (k)
         (ctak-aux
          k
          (call-with-current-continuation
           (lambda (k) (ctak-aux k (- x 1) y z)))
          (call-with-current-continuation
           (lambda (k) (ctak-aux k (- y 1) z x)))
          (call-with-current-continuation
           (lambda (k) (ctak-aux k (- z 1) x y))))))))

(let* ((stop #f)
       (nudgers
        (map (lambda (_)
               (thread-start!
                (make-thread
                 (lambda ()
                   (let lp ()
                     (if (not stop)
                         (begin
                           (thread-sleep! 0.001)
                           (lp))))))))
             '(1 2))))
  (let lp ((i 0))
    (if (< i 6)
        (begin
          (test-equal 7 (ctak 18 12 6))
          (lp (+ i 1)))))
  (set! stop #t)
  (for-each thread-join! nudgers))

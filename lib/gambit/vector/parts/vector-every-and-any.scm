(define-procedure (vector-every (pred procedure)
				(x vector)
				(y vector) ...)

  (define (vect-every-1 x)

    (define (vect-every-1 i last)
      (if (fx< i last)
          (and (macro-auto-force (pred (vector-ref x i)))
               (vect-every-1 (fx+ i 1) last))
          (pred (vector-ref x i))))  ;; last call in tail position

    (let ((len (vector-length x)))
      (or (fx= len 0)
          (vect-every-1 0 (fx- len 1)))))

  (define (vect-every-n len rev-x-y)

    (define (get-args i)
      (let loop ((lst rev-x-y)
                 (args '()))
        (if (pair? lst)
            (loop (cdr lst)
                  (cons
                   (vector-ref (car lst) i)
                   args))
            args)))

    (define (vect-every-n i last)
      (if (fx< i last)
          (and (macro-auto-force (apply pred (get-args i)))
               (vect-every-n (fx+ i 1) last))
          (apply pred (get-args i))))  ;; last call in tail position

    (or (fx= len 0)
        (vect-every-n 0 (fx- len 1))))

  (if (null? y)
      (vect-every-1 x)
      (if ##allow-length-mismatch?

          (let ((len-x (vector-length x))
                (x-y (cons x y)))
            (let loop ((lst y)
                       (rev-x-y (cons x '()))
                       (min-len len-x)
                       (arg-num 3))
              (if (pair? lst)
                  (let ((arg (car lst)))
                    (macro-force-vars (arg)
                      (macro-check-vector
                        arg
                        arg-num
                        (vector-every pred . x-y)
                        (let ((len-arg
                               (vector-length arg)))
                          (loop (cdr lst)
                                (cons arg rev-x-y)
                                (fxmin min-len len-arg)
                                (fx+ arg-num 1))))))
                  (vect-every-n min-len rev-x-y))))

          (let ((len-x (vector-length x))
                (x-y (cons x y)))
            (let loop ((lst y)
                       (rev-x-y (cons x '()))
                       (min-len len-x)
                       (max-len len-x)
                       (max-arg 2)
                       (arg-num 3))
              (if (pair? lst)
                  (let ((arg (car lst)))
                    (macro-force-vars (arg)
                      (macro-check-vector
                        arg
                        arg-num
                        (vector-every pred . x-y)
                        (let ((len-arg
                               (vector-length arg)))
                          (if (fx> len-arg max-len)
                              (loop (cdr lst)
                                    (cons arg rev-x-y)
                                    min-len
                                    len-arg
                                    arg-num
                                    (fx+ arg-num 1))
                              (loop (cdr lst)
                                    (cons arg rev-x-y)
                                    (fxmin min-len
                                           len-arg)
                                    max-len
                                    max-arg
                                    (fx+ arg-num 1)))))))
                  (if (fx= min-len max-len)
                      (vect-every-n min-len rev-x-y)
                      (##raise-length-mismatch-exception
                       max-arg
                       '()
                       vector-every
                       pred
                       x-y))))))))

(define-procedure (vector-any (pred procedure)
			      (x vector)
			      (y vector) ...)

  (define (vect-any-1 x)

    (define (vect-any-1 i last)
      (if (fx< i last)
          (or (macro-auto-force (pred (vector-ref x i)))
              (vect-any-1 (fx+ i 1) last))
          (pred (vector-ref x i))))  ;; last call in tail position

    (let ((len (vector-length x)))
      (and (fx> len 0)
           (vect-any-1 0 (fx- len 1)))))

  (define (vect-any-n len rev-x-y)

    (define (get-args i)
      (let loop ((lst rev-x-y)
                 (args '()))
        (if (pair? lst)
            (loop (cdr lst)
                  (cons
                   (vector-ref (car lst) i)
                   args))
            args)))

    (define (vect-any-n i last)
      (if (fx< i last)
          (or (macro-auto-force (apply pred (get-args i)))
              (vect-any-n (fx+ i 1) last))
          (apply pred (get-args i))))  ;; last call in tail position

    (and (fx> len 0)
         (vect-any-n 0 (fx- len 1))))

  (if (null? y)
      (vect-any-1 x)
      (if ##allow-length-mismatch?

          (let ((len-x (vector-length x))
                (x-y (cons x y)))
            (let loop ((lst y)
                       (rev-x-y (cons x '()))
                       (min-len len-x)
                       (arg-num 3))
              (if (pair? lst)
                  (let ((arg (car lst)))
                    (macro-force-vars (arg)
                      (macro-check-vector
                        arg
                        arg-num
                        (vector-any pred . x-y)
                        (let ((len-arg
                               (vector-length arg)))
                          (loop (cdr lst)
                                (cons arg rev-x-y)
                                (fxmin min-len len-arg)
                                (fx+ arg-num 1))))))
                  (vect-any-n min-len rev-x-y))))

          (let ((len-x (vector-length x))
                (x-y (cons x y)))
            (let loop ((lst y)
                       (rev-x-y (cons x '()))
                       (min-len len-x)
                       (max-len len-x)
                       (max-arg 2)
                       (arg-num 3))
              (if (pair? lst)
                  (let ((arg (car lst)))
                    (macro-force-vars (arg)
                      (macro-check-vector
                        arg
                        arg-num
                        (vector-any pred . x-y)
                        (let ((len-arg
                               (vector-length arg)))
                          (if (fx> len-arg max-len)
                              (loop (cdr lst)
                                    (cons arg rev-x-y)
                                    min-len
                                    len-arg
                                    arg-num
                                    (fx+ arg-num 1))
                              (loop (cdr lst)
                                    (cons arg rev-x-y)
                                    (fxmin min-len
                                           len-arg)
                                    max-len
                                    max-arg
                                    (fx+ arg-num 1)))))))
                  (if (fx= min-len max-len)
                      (vect-any-n min-len rev-x-y)
                      (##raise-length-mismatch-exception
                       max-arg
                       '()
                       vector-any
                       pred
                       x-y))))))))


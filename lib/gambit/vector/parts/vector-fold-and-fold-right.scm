(define-procedure (vector-fold (kons procedure)
                               (knil object)
                               (x vector)
                               (y vector) ...)

  (define (vect-fold-1 x)

    (define (vect-fold-1 state i)
      (if (fx< i (vector-length x))
          (vect-fold-1 (kons state (vector-ref x i))
                       (fx+ i 1))
          state))

    (vect-fold-1 knil 0))

  (define (vect-fold-n len rev-x-y)

    (define (vect-fold-n state i)
      (if (fx< i len)
          (let loop ((lst rev-x-y)
                     (args '()))
            (if (pair? lst)
                (loop (cdr lst)
                      (cons
                       (vector-ref (car lst) i)
                       args))
                (vect-fold-n (apply kons state args)
                             (fx+ i 1))))
          state))

    (vect-fold-n knil 0))

  (if (null? y)
      (vect-fold-1 x)
      (if ##allow-length-mismatch?

          (let ((len-x (vector-length x))
                (x-y (cons x y)))
            (let loop ((lst y)
                       (rev-x-y (cons x '()))
                       (min-len len-x)
                       (arg-num 4))
              (if (pair? lst)
                  (let ((arg (car lst)))
                    (macro-force-vars (arg)
                      (macro-check-vector
                        arg
                        arg-num
                        (vector-fold kons knil . x-y)
                        (let ((len-arg
                               (vector-length arg)))
                          (loop (cdr lst)
                                (cons arg rev-x-y)
                                (fxmin min-len len-arg)
                                (fx+ arg-num 1))))))
                  (vect-fold-n min-len rev-x-y))))

          (let ((len-x (vector-length x))
                (x-y (cons x y)))
            (let loop ((lst y)
                       (rev-x-y (cons x '()))
                       (min-len len-x)
                       (max-len len-x)
                       (max-arg 3)
                       (arg-num 4))
              (if (pair? lst)
                  (let ((arg (car lst)))
                    (macro-force-vars (arg)
                      (macro-check-vector
                        arg
                        arg-num
                        (vector-fold kons knil . x-y)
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
                      (vect-fold-n min-len rev-x-y)
                      (##raise-length-mismatch-exception
                       max-arg
                       '()
                       vector-fold
                       kons
                       knil
                       x-y))))))))

(define-procedure (vector-fold-right (kons procedure)
                                     (knil object)
                                     (x vector)
                                     (y vector) ...)

  (define (vect-fold-right-1 x)

    (define (vect-fold-right-1 state i)
      (if (fx< i 0)
          state
          (vect-fold-right-1 (kons state (vector-ref x i))
                             (fx- i 1))))

    (vect-fold-right-1 knil (fx- (vector-length x) 1)))

  (define (vect-fold-right-n len rev-x-y)

    (define (vect-fold-right-n state i)
      (if (fx< i 0)
          state
          (let loop ((lst rev-x-y)
                     (args '()))
            (if (pair? lst)
                (loop (cdr lst)
                      (cons
                       (vector-ref (car lst) i)
                       args))
                (vect-fold-right-n (apply kons state args)
                                   (fx- i 1))))))

    (vect-fold-right-n knil (fx- len 1)))

  (if (null? y)
      (vect-fold-right-1 x)
      (if ##allow-length-mismatch?

          (let ((len-x (vector-length x))
                (x-y (cons x y)))
            (let loop ((lst y)
                       (rev-x-y (cons x '()))
                       (min-len len-x)
                       (arg-num 4))
              (if (pair? lst)
                  (let ((arg (car lst)))
                    (macro-force-vars (arg)
                      (macro-check-vector
                        arg
                        arg-num
                        (vector-fold-right kons knil . x-y)
                        (let ((len-arg
                               (vector-length arg)))
                          (loop (cdr lst)
                                (cons arg rev-x-y)
                                (fxmin min-len len-arg)
                                (fx+ arg-num 1))))))
                  (vect-fold-right-n min-len rev-x-y))))

          (let ((len-x (vector-length x))
                (x-y (cons x y)))
            (let loop ((lst y)
                       (rev-x-y (cons x '()))
                       (min-len len-x)
                       (max-len len-x)
                       (max-arg 3)
                       (arg-num 4))
              (if (pair? lst)
                  (let ((arg (car lst)))
                    (macro-force-vars (arg)
                      (macro-check-vector
                        arg
                        arg-num
                        (vector-fold-right kons knil . x-y)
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
                      (vect-fold-right-n min-len rev-x-y)
                      (##raise-length-mismatch-exception
                       max-arg
                       '()
                       vector-fold-right
                       kons
                       knil
                       x-y))))))))


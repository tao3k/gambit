(define-primitive (every (pred   procedure)
                         (clist1 proper-or-circular-list)
                         (clists proper-or-circular-list) ...)

  (define (every-1 clist1)
    (or (not (pair? clist1))
        (let loop ((x clist1))
          (let ((rest (cdr x)))
            (if (pair? rest)
                (and (pred (car x))
                     (loop rest))
                (pred (car x)))))))

  (define (every-n clist1-clists)
    (let ((rests (primitive (cdrs clist1-clists))))
      (or (not (pair? rests))
          (let loop ((x clist1-clists) (rests rests))
            (let* ((args (primitive (cars x '())))
                   (next-rests (primitive (cdrs rests))))
              (if (pair? next-rests)
                  (and (apply pred args)
                       (loop rests next-rests))
                  (apply pred args)))))))

  (if (null? clists)
      (every-1 clist1)
      (every-n (cons clist1 clists))))

(define-procedure (every (pred   procedure)
                         (clist1 proper-or-circular-list)
                         (clists proper-or-circular-list) ...)

  (define (every-1 clst1)
    (macro-force-vars (clst1)
      (if (pair? clst1)
          (let loop ((x clst1))
            (let ((rest (cdr x)))
              (macro-force-vars (rest)
                (if (pair? rest)
                    (and (macro-auto-force (pred (car x)))
                         (loop rest))
                    (macro-check-proper-list-null* rest clist1 '(2 . clist1) ((%procedure%) pred clist1)
                      (pred (car x)))))))
          (macro-check-proper-list-null* clst1 clist1 '(2 . clist1) ((%procedure%) pred clist1)
            #t))))

  (define (every-n clist1-clists)

    (define (every-n* x rests)
      (let* ((args (primitive (cars x '())))
             (next-rests (primitive (cdrs rests))))
        (if (pair? next-rests)
            (and (macro-auto-force (apply pred args))
                 (every-n* rests next-rests))
            (macro-if-checks
             (if next-rests
                 (if (fx< next-rests 0)
                     (primitive (raise-length-mismatch-exception
                                 (argument-id (fx- 1 next-rests))
                                 '()
                                 (%procedure%)
                                 pred
                                 clist1-clists))
                     (macro-fail-check-proper-list
                      (argument-id (fx+ 1 next-rests))
                      ((%procedure%) pred . clist1-clists)))
                 (apply pred args))
             (apply pred args)))))

    (let ((rests (primitive (cdrs clist1-clists))))
      (or (not rests)
          (macro-if-checks
           (if (fixnum? rests)
               (if (fx< rests 0)
                   (primitive (raise-length-mismatch-exception
                               (argument-id (fx- 1 rests))
                               '()
                               (%procedure%)
                               pred
                               clist1-clists))
                   (macro-fail-check-list
                    (argument-id (fx+ 1 rests))
                    ((%procedure%) pred . clist1-clists)))
               (every-n* clist1-clists rests))
           (every-n* clist1-clists rests)))))

  (define (argument-id i)
    (if (fx= i 2) '(2 . clist1) i))

  (if (null? clists)
      (every-1 clist1)
      (every-n (cons clist1 clists))))

(define-procedure (zip (clist1 proper-or-circular-list)
                       (clist2 proper-or-circular-list (macro-absent-obj))
                       (clists proper-or-circular-list) ...)

  (define (zip-1 clist1)

    (define (zip-1* lst1)
      (macro-force-vars (lst1)
        (if (pair? lst1)
            (let* ((result (list (car lst1)))
                   (tail (zip-1* (cdr lst1))))
              (macro-if-checks
               (if (fixnum? tail)
                   tail
                   (cons result tail))
               (cons result tail)))
            (macro-if-checks
             (if (null? lst1)
                 '()
                 1)
             '()))))

    (macro-if-checks
     (let ((result (zip-1* clist1)))
       (if (fixnum? result)
           (macro-fail-check-proper-list
            '(1 . clist1)
            ((%procedure%) clist1))
           result))
     (zip-1* clist1)))

  (define (zip-2 clist1 clist2)

    (define (zip-2* lst1 lst2)
      (macro-force-vars (lst1 lst2)
        (if (pair? lst1)
            (if (pair? lst2)
                (let* ((result (list (car lst1) (car lst2)))
                       (tail (zip-2* (cdr lst1) (cdr lst2))))
                  (macro-if-checks
                   (if (fixnum? tail)
                       tail
                       (cons result tail))
                   (cons result tail)))
                (macro-if-checks
                 (if (null? lst2)
                     '()
                     2)
                 '()))
            (macro-if-checks
             (if (null? lst1)
                 (if (or (null? lst2) (pair? lst2))
                     '()
                     2)
                 1)
             '()))))

    (macro-if-checks
     (let ((result (zip-2* clist1 clist2)))
       (if (fixnum? result)
           (macro-fail-check-proper-list
            (case result ((1) '(1 . clist1)) (else '(2 . clist2)))
            ((%procedure%) clist1 clist2))
           result))
     (zip-2* clist1 clist2)))

  (define (zip-n clists)

    (define (zip-n* lsts)
      (let ((rests (primitive (cdrs lsts))))
        (cond ((pair? rests)
               (let* ((result (primitive (cars lsts '())))
                      (tail (zip-n* rests)))
                 (macro-if-checks
                  (if (fixnum? tail)
                      tail
                      (cons result tail))
                  (cons result tail))))
              ((fixnum? rests)
               (if (fx> rests 0)
                   rests
                   '()))
              (else
               '()))))

    (macro-if-checks
     (let ((result (zip-n* clists)))
       (if (fixnum? result)
           (macro-fail-check-proper-list
            (case result ((1) '(1 . clist1)) ((2) '(2 . clist2)) (else result))
            ((%procedure%) . clists))
           result))
     (zip-n* clists)))

  (cond ((eq? clist2 (macro-absent-obj))
         ;; 1 parameter
         (zip-1 clist1))

        ((null? clists)
         ;; 2 parameters
         (zip-2 clist1 clist2))

        (else
         ;; 3 parameters or more
         (zip-n (cons clist1 (cons clist2 clists))))))

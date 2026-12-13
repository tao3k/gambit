(define-macro (macro-nth pair n)
  `(let ((x (primitive (nth-pair ,pair ,n))))
     (macro-check-deeper-pair-tree-pair x '(1 . pair) ((%procedure%) pair)
       (car x))))

(define-prim&proc (first (pair pair))
  (car pair))

(define-prim&proc (second (pair pair))
  (macro-nth pair 1))

(define-prim&proc (third (pair pair))
  (macro-nth pair 2))

(define-prim&proc (fourth (pair pair))
  (macro-nth pair 3))

(define-prim&proc (fifth (pair pair))
  (macro-nth pair 4))

(define-prim&proc (sixth (pair pair))
  (macro-nth pair 5))

(define-prim&proc (seventh (pair pair))
  (macro-nth pair 6))

(define-prim&proc (eighth (pair pair))
  (macro-nth pair 7))

(define-prim&proc (ninth (pair pair))
  (macro-nth pair 8))

(define-prim&proc (tenth (pair pair))
  (macro-nth pair 9))

(define-prim&proc (not-pair? (x object))
  (not (pair? x)))

(define-prim&proc (null-list? (list proper-list))
  (if (pair? list) ;; does not check that list is not a dotted list
      #f
      (macro-check-proper-list-null list '(1 . list) ((%procedure%) list)
        #t)))

(define-prim&proc (car+cdr (pair pair))
  (values (car pair) (cdr pair)))

(define-procedure (list= (elt=  procedure)
                         (list1 proper-list (macro-absent-obj))
                         (list2 proper-list (macro-absent-obj))
                         (lists proper-list) ...)

  (define (compare list1 list2)
    (or (eq? list1 list2)
        (if (pair? list1)
            (if (pair? list2)
                (and (elt= (car list1) (car list2))
                     (compare (cdr list1) (cdr list2)))
                (macro-if-checks
                 (if (null? list2)
                     #f
                     2) ;; list2 not proper list
                 #f))
            (if (pair? list2)
                (macro-if-checks
                 (if (null? list1)
                     #f
                     1) ;; list1 not proper list
                 #f)
                (macro-if-checks
                 (if (null? list1)
                     2  ;; list2 not proper list because we know list2 != '()
                     1) ;; list1 not proper list
                 #f)))))

  (if (or (eq? list1 (macro-absent-obj))
          (eq? list2 (macro-absent-obj)))
      #t
      (let loop ((list1 list1) (list2 list2) (lists lists) (arg-num 1))
        (let ((result (compare list1 list2)))
          (macro-if-checks
           (if (fixnum? result)
               (macro-fail-check-proper-list
                (fx+ arg-num result)
                ((%procedure%) elt= list1 list2 . lists))
               (and result
                    (if (pair? lists)
                        (loop list2 (car lists) (cdr lists) (fx+ arg-num 1))
                        #t)))
           (and result
                (if (pair? lists)
                    (loop list2 (car lists) (cdr lists) (fx+ arg-num 1))
                    #t)))))))

(define-primitive (any (pred   procedure)
                       (clist1 proper-or-circular-list)
                       (clists proper-or-circular-list) ...)

  (define (any-1 clist1)
    (and (pair? clist1)
         (let loop ((x clist1))
           (let ((rest (cdr x)))
             (if (pair? rest)
                 (or (pred (car x))
                     (loop rest))
                 (pred (car x)))))))

  (define (any-n clist1-clists)
    (let ((rests (primitive (cdrs clist1-clists))))
      (and (pair? rests)
           (let loop ((x clist1-clists) (rests rests))
             (let* ((args (primitive (cars x '())))
                    (next-rests (primitive (cdrs rests))))
               (if (pair? next-rests)
                   (or (apply pred args)
                       (loop rests next-rests))
                   (apply pred args)))))))

  (if (null? clists)
      (any-1 clist1)
      (any-n (cons clist1 clists))))

(define-procedure (any (pred   procedure)
                       (clist1 proper-or-circular-list)
                       (clists proper-or-circular-list) ...)

  (define (any-1 clst1)
    (macro-force-vars (clst1)
      (if (pair? clst1)
          (let loop ((x clst1))
            (let ((rest (cdr x)))
              (macro-force-vars (rest)
                (if (pair? rest)
                    (or (macro-auto-force (pred (car x)))
                        (loop rest))
                    (macro-check-proper-list-null* rest clist1 '(2 . clist1) ((%procedure%) pred clist1)
                      (pred (car x)))))))
          (macro-check-proper-list-null* clst1 clist1 '(2 . clist1) ((%procedure%) pred clist1)
            #f))))

  (define (any-n clist1-clists)

    (define (any-n* x rests)
      (let* ((args (primitive (cars x '())))
             (next-rests (primitive (cdrs rests))))
        (if (pair? next-rests)
            (or (macro-auto-force (apply pred args))
                (any-n* rests next-rests))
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
      (and rests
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
                (any-n* clist1-clists rests))
            (any-n* clist1-clists rests)))))

  (define (argument-id i)
    (if (fx= i 2) '(2 . clist1) i))

  (if (null? clists)
      (any-1 clist1)
      (any-n (cons clist1 clists))))


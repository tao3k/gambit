(define-procedure (unzip5 (list proper-list))

  (define (one-of-the-lists-is-too-short)
    (##fail-check-deeper-pair-tree '(1 . list) (%procedure%) list))

  (define (unzip lst rev-res1 rev-res2 rev-res3 rev-res4 rev-res5)
    (macro-force-vars (lst)
      (if (pair? lst)
          (let ((rest (car lst)))
            (if (pair? rest)
                (let ((elem1 (car rest))
                      (rest (cdr rest)))
                  (if (pair? rest)
                      (let ((elem2 (car rest))
                            (rest (cdr rest)))
                        (if (pair? rest)
                            (let ((elem3 (car rest))
                                  (rest (cdr rest)))
                              (if (pair? rest)
                                  (let ((elem4 (car rest))
                                        (rest (cdr rest)))
                                    (if (pair? rest)
                                        (let ((elem5 (car rest)))
                                          (unzip (cdr lst)
                                                 (cons elem1 rev-res1)
                                                 (cons elem2 rev-res2)
                                                 (cons elem3 rev-res3)
                                                 (cons elem4 rev-res4)
                                                 (cons elem5 rev-res5)))
                                        (one-of-the-lists-is-too-short)))
                                  (one-of-the-lists-is-too-short)))
                            (one-of-the-lists-is-too-short)))
                      (one-of-the-lists-is-too-short)))
                (one-of-the-lists-is-too-short)))
          (macro-if-checks
           (if (null? lst)
               (values (reverse rev-res1)
                       (reverse rev-res2)
                       (reverse rev-res3)
                       (reverse rev-res4)
                       (reverse rev-res5))
               (macro-fail-check-proper-list
                '(1 . list)
                ((%procedure%) list)))
           (values (reverse rev-res1)
                   (reverse rev-res2)
                   (reverse rev-res3)
                   (reverse rev-res4)
                   (reverse rev-res5))))))

  (unzip list '() '() '() '() '()))

(define-procedure (count (pred   procedure)
                         (clist1 proper-or-circular-list)
                         (clist2 proper-or-circular-list (macro-absent-obj))
                         (clists proper-or-circular-list) ...)

  (define (count-1 lst1 result)
    (macro-force-vars (lst1)
      (if (pair? lst1)
          (count-1 (cdr lst1)
                   (if (pred (car lst1))
                       (fx+ result 1)
                       result))
          (macro-check-proper-list-null
            lst1
            '(2 . clist1)
            ((%procedure%) pred clist1)
            result))))

  (define (count-2 lst1 lst2 result)
    (macro-force-vars (lst1 lst2)
      (if (pair? lst1)
          (if (pair? lst2)
              (count-2 (cdr lst1)
                       (cdr lst2)
                       (if (pred (car lst1) (car lst2))
                           (fx+ result 1)
                           result))
              (macro-check-proper-list-null
                lst2
                '(3 . clist2)
                ((%procedure%) pred clist1 clist2)
                result))
          (macro-check-proper-list-null
            lst1
            '(2 . clist1)
            ((%procedure%) pred clist1 clist2)
            result))))

  (define (count-n lsts result)
    (let ((rests (primitive (cdrs lsts))))
      (cond ((pair? rests)
             (count-n rests
                      (if (apply pred (primitive (cars lsts '())))
                          (fx+ result 1)
                          result)))
            ((fixnum? rests)
             (if (fx> rests 0)
                 (macro-fail-check-proper-list
                  (case rests ((1) '(2 . clist1)) ((2) '(3 . clist2)) (else (fx+ rests 1)))
                  ((%procedure%) pred clist1 clist2 . clists))
                 result))
            (else
             result))))

  (cond ((eq? clist2 (macro-absent-obj))
         ;; 1 parameter
         (count-1 clist1 0))

        ((null? clists)
         ;; 2 parameters
         (count-2 clist1 clist2 0))

        (else
         ;; 3 parameters or more
         (count-n (cons clist1 (cons clist2 clists)) 0))))

#|

;; TODO:

pair-fold kons knil clist1 clist2 ... -> value

pair-fold-right kons knil clist1 clist2 ... -> value

reduce f ridentity list -> value

reduce-right f ridentity list -> value

unfold p f g seed [tail-gen] -> list

unfold-right p f g seed [tail] -> list

append-map  f clist1 clist2 ... -> value
append-map! f clist1 clist2 ... -> value

map! f list1 clist2 ... -> list

map-in-order f clist1 clist2 ... -> list

pair-for-each f clist1 clist2 ... -> unspecific

filter-map f clist1 clist2 ... -> list

find pred clist -> value

find-tail pred clist -> pair or false

take-while  pred clist -> list
take-while! pred clist -> list

drop-while pred clist -> list

span   pred clist -> [list clist]
span!  pred list  -> [list list]
break  pred clist -> [list clist]
break! pred list  -> [list list]

list-index pred clist1 clist2 ... -> integer or false

delete-duplicates  list [=] -> list
delete-duplicates! list [=] -> list

alist-cons key datum alist -> alist

alist-copy alist -> alist

alist-delete  key alist [=] -> alist
alist-delete! key alist [=] -> alist

lset<= = list1 ... -> boolean

lset= = list1 list2 ... -> boolean

lset-adjoin = list elt1 ... -> list

lset-union = list1 ... -> list

lset-intersection = list1 list2 ... -> list

lset-difference = list1 list2 ... -> list

lset-xor = list1 ... -> list

lset-diff+intersection = list1 list2 ... -> [list list]

lset-union!             = list1 ... -> list
lset-intersection!      = list1 list2 ... -> list
lset-difference!        = list1 list2 ... -> list
lset-xor!               = list1 ... -> list
lset-diff+intersection! = list1 list2 ... -> [list list]

|#

;;;============================================================================

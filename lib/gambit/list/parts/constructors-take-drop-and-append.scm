(define-prim&proc (cons* (elt1 object)
                         (elts object) ...)
  (if (pair? elts)
      (let loop ((x elt1) (probe elts))
        (let ((y (car probe))
              (tail (cdr probe)))
          (set-car! probe x)
          (if (pair? tail)
              (loop y tail)
              (begin
                (set-cdr! probe y)
                elts))))
      elt1))

(define-prim&proc (make-list (k    index)
                             (fill object 0))
  (let loop ((i k) (result '()))
    (if (fx> i 0)
        (loop (fx- i 1) (cons fill result))
        result)))

(define-prim&proc (list-tabulate (n         index)
                                 (init-proc procedure))
  (let loop ((i n) (result '()))
    (if (fx> i 0)
        (let ((i (fx- i 1)))
          (loop i (cons (init-proc i) result)))
        result)))

(define-primitive (proper-list-copy (obj object))
  (let loop ((probe obj) (rev-result '()))
    (macro-force-vars (probe)
      (if (pair? probe)
          (loop (cdr probe) (cons (car probe) rev-result))
          (and (null? probe) ;; return #f when argument is not a proper list
               (reverse! rev-result))))))

(define-prim&proc (list-copy (obj object))
  (let loop ((probe obj) (rev-result '()))
    (macro-force-vars (probe)
      (if (pair? probe)
          (loop (cdr probe) (cons (car probe) rev-result))
          (append-reverse! rev-result probe)))))

(define-prim&proc (circular-list (elt1 object)
                                 (elts object) ...)
  (let ((result (cons elt1 elts)))
    (set-cdr! (last-pair result) result)
    result))

(define-primitive (iota-fixnum (count index)
                               (start fixnum 0))
  (let loop ((i count) (result '()))
    (if (fx> i 0)
        (let ((i (fx- i 1)))
          (loop i (cons (fx+ start i) result)))
        result)))

(define-prim&proc (iota (count index)
                        (start number 0)
                        (step  number 1))
  (if (and (eqv? step 1)
           (fixnum? start)
           (primitive (fx+? (fx- count 1) start)))

      (primitive (iota-fixnum count start))

      (let loop ((i count) (result '()))
        (if (fx> i 0)
            (let ((i (fx- i 1)))
              (loop i (cons (+ start (* step i)) result)))
            result))))

(define-primitive (take (x list)
                        (i index))
  (let loop ((probe x)
             (j i)
             (rev-result '()))
    (if (fx> j 0)
        (loop (cdr probe)
              (fx- j 1)
              (cons (car probe) rev-result))
        (reverse! rev-result))))

(define-procedure (take (x object)
                        (i index))
  (let loop ((probe x)
             (j i)
             (rev-result '()))
    (if (fx> j 0)
        (macro-force-vars (probe)
          (macro-if-checks
           (if (pair? probe)
               (loop (cdr probe)
                     (fx- j 1)
                     (cons (car probe) rev-result))
               (primitive (raise-range-exception '(2 . i) (%procedure%) x i)))
           (loop (cdr probe)
                 (fx- j 1)
                 (cons (car probe) rev-result))))
        (reverse! rev-result))))

(define-primitive (drop (x object)
                        (i index))
  (let loop ((probe x)
             (j i))
    (if (fx> j 0)
        (loop (cdr probe)
              (fx- j 1))
        probe)))

(define-procedure (drop (x object)
                        (i index))
  (let loop ((probe x)
             (j i))
    (if (fx> j 0)
        (macro-force-vars (probe)
          (macro-if-checks
           (if (pair? probe)
               (loop (cdr probe)
                     (fx- j 1))
               (primitive (raise-range-exception '(2 . i) (%procedure%) x i)))
           (loop (cdr probe)
                 (fx- j 1))))
        probe)))

(define-prim&proc (take-right (flist finite-list)
                              (i     index))

  (define (find-end lead lag)
    (macro-force-vars (lead lag)
      (if (pair? lead)
          (if (pair? lag) ;; check for bad mutation by other thread
              (find-end (cdr lead) (cdr lag))
              (primitive (raise-range-exception '(2 . i) (%procedure%) flist i)))
          lag)))

  (let loop ((lead flist)
             (j i))
    (if (fx> j 0)
        (macro-force-vars (lead)
          (macro-if-checks
           (if (pair? lead)
               (loop (cdr lead)
                     (fx- j 1))
               (primitive (raise-range-exception '(2 . i) (%procedure%) flist i)))
           (loop (cdr lead)
                 (fx- j 1))))
        (find-end lead flist))))

(define-prim&proc (drop-right (flist finite-list)
                              (i     index))

  (define (find-end lead lag)
    (macro-force-vars (lead lag)
      (if (pair? lead)
          (if (pair? lag) ;; check for bad mutation by other thread
              (cons (car lag) (find-end (cdr lead) (cdr lag)))
              (primitive (raise-range-exception '(2 . i) (%procedure%) flist i)))
          '())))

  (let loop ((lead flist)
             (j i))
    (if (fx> j 0)
        (macro-force-vars (lead)
          (macro-if-checks
           (if (pair? lead)
               (loop (cdr lead)
                     (fx- j 1))
               (primitive (raise-range-exception '(2 . i) (%procedure%) flist i)))
           (loop (cdr lead)
                 (fx- j 1))))
        (find-end lead flist))))

(define-prim&proc (take! (x object)
                         (i index))
  (if (fx= i 0)
      '()
      (let loop ((probe x)
                 (j (fx- i 1)))
        (macro-force-vars (probe)
          (macro-if-checks
           (if (pair? probe)
               (if (fx> j 0)
                   (loop (cdr probe)
                         (fx- j 1))
                   (macro-check-mutable probe '(1 . x) ((%procedure%) x i)
                     (begin
                       (set-cdr! probe '())
                       x)))
               (primitive (raise-range-exception '(2 . i) (%procedure%) x i)))
           (if (fx> j 0)
               (loop (cdr probe)
                     (fx- j 1))
               (begin
                 (set-cdr! probe '())
                 x)))))))

(define-prim&proc (drop-right! (flist finite-list)
                               (i     index))

  (define (find-end lead lag)
    (macro-force-vars (lead lag)
      (if (pair? lag) ;; check for bad mutation by other thread
          (if (pair? lead)
              (find-end (cdr lead) (cdr lag))
              (macro-check-mutable lag '(1 . flist) ((%procedure%) flist i)
                (begin
                  (set-cdr! lag '())
                  flist)))
          (primitive (raise-range-exception '(2 . i) (%procedure%) flist i)))))

  (let loop ((lead flist)
             (j i))
    (macro-force-vars (lead)
      (if (fx> j 0)
          (macro-if-checks
           (if (pair? lead)
               (loop (cdr lead)
                     (fx- j 1))
               (primitive (raise-range-exception '(2 . i) (%procedure%) flist i)))
           (loop (cdr lead)
                 (fx- j 1)))
          (if (pair? lead)
              (find-end (cdr lead) flist)
              '())))))

(define-primitive (split-at (x object)
                            (i index))
  (let loop ((probe x)
             (j i)
             (rev-take '()))
    (if (fx> j 0)
        (loop (cdr probe)
              (fx- j 1)
              (cons (car probe) rev-take))
        (values (reverse! rev-take) probe))))

(define-procedure (split-at (x object)
                            (i index))
  (let loop ((probe x)
             (j i)
             (rev-take '()))
    (if (fx> j 0)
        (macro-force-vars (probe)
          (macro-if-checks
           (if (pair? probe)
               (loop (cdr probe)
                     (fx- j 1)
                     (cons (car probe) rev-take))
               (primitive (raise-range-exception '(2 . i) (%procedure%) x i)))
           (loop (cdr probe)
                 (fx- j 1)
                 (cons (car probe) rev-take))))
        (values (reverse! rev-take) probe))))

(define-prim&proc (split-at! (x object)
                             (i index))
  (if (fx= i 0)
      (values '() x)
      (let loop ((probe x)
                 (j (fx- i 1)))
        (macro-force-vars (probe)
          (macro-if-checks
           (if (pair? probe)
               (if (fx> j 0)
                   (loop (cdr probe)
                         (fx- j 1))
                   (macro-check-mutable probe '(1 . x) ((%procedure%) x i)
                     (let ((tail (cdr probe)))
                       (set-cdr! probe '())
                       (values x tail))))
               (primitive (raise-range-exception '(2 . i) (%procedure%) x i)))
           (if (fx> j 0)
               (loop (cdr probe)
                     (fx- j 1))
               (let ((tail (cdr probe)))
                 (set-cdr! probe '())
                 (values x tail))))))))

(define-primitive (last-pair (pair pair))
  (let loop ((probe pair))
    (let ((tail (cdr probe)))
      (if (pair? tail)
          (loop tail)
          probe))))

(define-procedure (last-pair (pair pair))
  (let loop ((probe pair))
    (let ((tail (cdr probe)))
      (macro-force-vars (tail)
        (if (pair? tail)
            (loop tail)
            probe)))))

(define-prim&proc (last (pair pair))
  (let loop ((probe pair))
    (let ((tail (cdr probe)))
      (macro-force-vars (tail)
        (if (pair? tail)
            (loop tail)
            (car probe))))))

(define-primitive (butlast (pair pair))

  (define (butlast probe)
    (if (pair? (cdr probe))
        (cons (car probe) (butlast (cdr probe)))
        '()))

  (butlast pair))

(define-primitive (concatenate-reverse (rlist-of-lists proper-list)
                                       (separator      proper-list '()))
  (if (pair? rlist-of-lists)
      (let loop ((rlst (cdr rlist-of-lists)) (result (car rlist-of-lists)))
        (if (pair? rlst)
            (loop (cdr rlst)
                  (primitive (append2 (car rlst)
                                      (if (eq? separator '())
                                          result
                                          (primitive (append2 separator
                                                              result))))))
            result))
      '()))

(define-primitive (concatenate (list-of-lists proper-list)
                               (separator     proper-list '()))
  (primitive (concatenate-reverse (reverse list-of-lists) separator)))

(define-procedure (concatenate (list-of-lists proper-list)
                               (separator     proper-list '()))

  (define (fail-check-list1)
    (macro-fail-check-list
     '(1 . list-of-lists)
     ((%procedure%) list-of-lists %separator)))

  (define (fail-check-proper-list1)
    (macro-fail-check-proper-list
     '(1 . list-of-lists)
     ((%procedure%) list-of-lists %separator)))

  (define (fail-check-list-list1)
    (macro-fail-check-list-list
     '(1 . list-of-lists)
     ((%procedure%) list-of-lists %separator)))

  (define (fail-check-list2)
    (macro-fail-check-list
     '(2 . separator)
     ((%procedure%) list-of-lists %separator)))

  (define (fail-check-proper-list2)
    (macro-fail-check-proper-list
     '(2 . separator)
     ((%procedure%) list-of-lists %separator)))

  (define (add-force-list! last probe)
    (macro-force-vars (probe)
      (add-list! last probe)))

  (define (add-list! last probe)
    (if (pair? probe)
        (add-pair! last probe)
        last))

  (define (add-pair! last probe)
    (let ((cdr-probe (cdr probe)))
      (macro-force-vars (cdr-probe)
        (let ((next (cons (car probe) cdr-probe)))
          (set-cdr! last next)
          (add-list! next cdr-probe)))))

  (define (concat-with-null-separator lst-of-lst)
    ;; lst-of-lst is known to be a pair and there is no separator
    ;; This procedure calls itself recursively to find the first pair element
    ;; of list-of-lists.
    (let* ((elem (car lst-of-lst))
           (rest (cdr lst-of-lst)))
      (macro-force-vars (rest)
        (if (pair? rest)

            (macro-force-vars (elem)
              (if (pair? elem)

                  (let ()

                    ;; first pair element of list-of-lists found

                    (define (concat-next-list result last rest)
                      (let ((elem (car rest))
                            (rest (cdr rest)))
                        (macro-force-vars (rest)
                          (if (pair? rest)
                              (macro-force-vars (elem)
                                (if (pair? elem)
                                    (let ((last (add-pair! last elem)))
                                      (macro-if-checks
                                       (if (null? (cdr last))
                                           ;; elem is a proper list
                                           (concat-next-list result last rest)
                                           (fail-check-list-list1))
                                       (concat-next-list result last rest)))
                                    (macro-if-checks
                                     (if (null? elem)
                                         (concat-next-list result last rest)
                                         (fail-check-list-list1))
                                     (concat-next-list result last rest))))
                              (begin
                                (set-cdr! last elem)
                                (macro-if-checks
                                 (if (null? rest)
                                     result
                                     (fail-check-proper-list1))
                                 result))))))

                    (let* ((cdr-elem (cdr elem))
                           (result (cons (car elem) cdr-elem))
                           (last (add-force-list! result cdr-elem)))
                      (macro-if-checks
                       (if (null? (cdr last))
                           ;; elem is a proper list
                           (concat-next-list result last rest)
                           (fail-check-list-list1))
                       (concat-next-list result last rest))))

                  (macro-if-checks
                   (if (null? elem)
                       (concat-with-null-separator rest)
                       (fail-check-list-list1))
                   (concat-with-null-separator rest))))

            (macro-if-checks
             (if (null? rest)
                 elem
                 (fail-check-proper-list1))
             elem)))))

  (define (concat-with-pair-separator)
    ;; list-of-lists is known to be a pair and separator is known to be a pair
    (let* ((elem (car list-of-lists))
           (rest (cdr list-of-lists)))
      (macro-force-vars (rest)
        (if (pair? rest)

            (macro-force-vars (elem)
              (let ()

                (define (concat-separator result last rest)
                  (let ((last (add-list! last separator)))
                    (macro-if-checks
                     (if (null? (cdr last))
                         ;; separator is a proper list
                         (concat-next-list result last rest)
                         (fail-check-proper-list2))
                     (concat-next-list result last rest))))

                (define (concat-next-list result last rest)
                  (let ((elem (car rest))
                        (rest (cdr rest)))
                    (macro-force-vars (rest)
                      (if (pair? rest)
                          (macro-force-vars (elem)
                            (if (pair? elem)
                                (let ((last (add-pair! last elem)))
                                  (macro-if-checks
                                   (if (null? (cdr last))
                                       ;; elem is a proper list
                                       (concat-separator result last rest)
                                       (fail-check-list-list1))
                                   (concat-separator result last rest)))
                                (macro-if-checks
                                 (if (null? elem)
                                     (concat-separator result last rest)
                                     (fail-check-list-list1))
                                 (concat-separator result last rest))))
                          (begin
                            (set-cdr! last elem)
                            (macro-if-checks
                             (if (null? rest)
                                 result
                                 (fail-check-proper-list1))
                             result))))))

                (if (pair? elem)
                    (let* ((cdr-elem (cdr elem))
                           (result (cons (car elem) cdr-elem))
                           (last (add-force-list! result cdr-elem)))
                      (macro-if-checks
                       (if (null? (cdr last))
                           ;; elem is a proper list
                           (concat-separator result last rest)
                           (fail-check-list-list1))
                       (concat-separator result last rest)))
                    (let* ((cdr-separator (cdr separator))
                           (result (cons (car separator) cdr-separator))
                           (last (add-force-list! result cdr-separator)))
                      (macro-if-checks
                       (if (null? elem)
                           ;; elem is a proper list
                           (if (null? (cdr last))
                               ;; separator is a proper list
                               (concat-next-list result last rest)
                               (fail-check-proper-list2))
                           (fail-check-list-list1))
                       (concat-next-list result last rest))))))

            ;; end of list-of-lists
            (macro-if-checks
             (if (null? rest)
                 elem
                 (fail-check-proper-list1))
             elem)))))

  (if (pair? list-of-lists)

      (if (pair? separator)
          (concat-with-pair-separator)
          (macro-if-checks
           (if (null? separator)
               (concat-with-null-separator list-of-lists)
               (fail-check-list2))
           (concat-with-null-separator list-of-lists)))

      (macro-if-checks
       (if (null? list-of-lists)
           (if (or (null? separator) (pair? separator))
               '()
               (fail-check-list2))
           (fail-check-list1))
       '())))

(define-primitive (concatenate! (list-of-lists proper-list))
  (if (pair? list-of-lists)
      (let loop1 ((lst list-of-lists))
        (let ((elem (car lst))
              (rest (cdr lst)))
          (if (pair? rest)
              (if (pair? elem)
                  (let loop2 ((result elem)
                              (lst rest)
                              (last (last-pair elem)))
                    (let ((elem (car lst))
                          (rest (cdr lst)))
                      (set-cdr! last elem)
                      (if (pair? rest)
                          (loop2 result
                                 rest
                                 (last-pair last))
                          result)))
                  (loop1 rest))
              elem)))
      '()))


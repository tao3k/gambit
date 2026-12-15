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


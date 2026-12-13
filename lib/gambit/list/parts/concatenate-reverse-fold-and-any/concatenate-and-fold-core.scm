(define-procedure (concatenate! (list-of-lists proper-list))

  (define (last-pair-with-auto-forcing! pair)
    (let loop ((probe pair))
      (let ((tail (cdr probe)))
        (macro-if-auto-forcing
         (macro-force-vars (tail)
           (begin
             (set-cdr! probe tail)
             (if (pair? tail)
                 (loop tail)
                 probe)))
         (if (pair? tail)
             (loop tail)
             probe)))))

  (if (pair? list-of-lists)

      (let loop1 ((lst list-of-lists))
        (let ((elem (car lst))
              (rest (cdr lst)))
          (macro-force-vars (rest)
            (if (pair? rest)

                (macro-force-vars (elem)
                  (if (pair? elem)

                      ;; first pair element of list-of-lists found
                      (let loop2 ((result elem)
                                  (lst rest)
                                  (last (last-pair-with-auto-forcing! elem)))
                        (macro-check-list-list-null
                          (cdr last)
                          '(1 . list-of-lists)
                          ((%procedure%) list-of-lists)
                          (macro-check-mutable last '(1 . list-of-lists) ((%procedure%) list-of-lists)
                            (let ((elem (car lst))
                                  (rest (cdr lst)))
                              (set-cdr! last elem)
                              (macro-force-vars (rest)
                                (if (pair? rest)
                                    (loop2 result
                                           rest
                                           (last-pair-with-auto-forcing! last))
                                    (macro-check-proper-list-null
                                      rest
                                      '(1 . list-of-lists)
                                      ((%procedure%) list-of-lists)
                                      result)))))))

                      ;; first pair element not yet found
                      (macro-check-list-list-null
                        elem
                        '(1 . list-of-lists)
                        ((%procedure%) list-of-lists)
                        (loop1 rest))))

                ;; all elements of list-of-lists before last are null
                (macro-check-proper-list-null
                  rest
                  '(1 . list-of-lists)
                  ((%procedure%) list-of-lists)
                  elem)))))

      (macro-check-list-null
        list-of-lists
        '(1 . list-of-lists)
        ((%procedure%) list-of-lists)
        '())))

;; ##reverse! defined in _kernel.scm

(define-procedure (reverse! (list proper-list))
  (let loop ((prev '()) (curr list))
    (macro-force-vars (curr)
      (if (pair? curr)
          (macro-check-mutable curr '(1 . list) ((%procedure%) list)
            (let ((next (cdr curr)))
              (set-cdr! curr prev)
              (loop curr next)))
          (macro-check-proper-list-null* curr list '(1 . list) ((%procedure%) list)
            prev)))))

(define-primitive (append-reverse (rev-head proper-list)
                                  (tail     list))
  (let loop ((x rev-head) (result tail))
    (if (pair? x)
        (loop (cdr x) (cons (car x) result))
        result)))

(define-procedure (append-reverse (rev-head proper-list)
                                  (tail     list))
  (let loop ((x rev-head) (result tail))
    (macro-force-vars (x)
      (if (pair? x)
          (loop (cdr x) (cons (car x) result))
          (macro-check-proper-list-null* x rev-head '(1 . rev-head) ((%procedure%) rev-head tail)
            result)))))

;; ##append-reverse! defined in _kernel.scm

(define-procedure (append-reverse! (rev-head proper-list)
                                   (tail     list))
  (let loop ((prev tail) (curr rev-head))
    (macro-force-vars (curr)
      (if (pair? curr)
          (macro-check-mutable curr '(1 . rev-head) ((%procedure%) rev-head tail)
            (let ((next (cdr curr)))
              (set-cdr! curr prev)
              (loop curr next)))
          (macro-check-proper-list-null* curr rev-head '(1 . rev-head) ((%procedure%) rev-head tail)
            prev)))))

(define-primitive (fold (kons   procedure)
                        (knil   object)
                        (clist1 proper-or-circular-list)
                        (clists proper-or-circular-list) ...)

  (define (fold-1 clist1)
    (let loop ((r knil) (x clist1))
      (if (pair? x)
          (loop (kons (car x) r)
                (cdr x))
          r)))

  (define (fold-n lsts)
    (let loop ((r knil) (x lsts))
      (let ((rests (primitive (cdrs x))))
        (if (pair? rests)
            (loop (apply kons (primitive (cars x (list r))))
                  rests)
            r))))

  (if (null? clists)
      (fold-1 clist1)
      (fold-n (cons clist1 clists))))

(define-procedure (fold (kons   procedure)
                        (knil   object)
                        (clist1 proper-or-circular-list)
                        (clists proper-or-circular-list) ...)

  (define (fold-1 clst1)
    (let loop ((r knil) (x clst1))
      (macro-force-vars (x)
        (if (pair? x)
            (loop (kons (car x) r)
                  (cdr x))
            (macro-check-proper-list-null* x clist1 '(3 . clist1) ((%procedure%) kons knil clist1)
              r)))))

  (define (fold-n clist1-clists)

    (define (fold-n* r x rests)
      (if (not rests)
          r
          (if (pair? rests)
              (fold-n* (apply kons (primitive (cars x (list r))))
                       rests
                       (primitive (cdrs rests)))
              (macro-if-checks
               (if (fx< rests 0)
                   (primitive (raise-length-mismatch-exception
                               (argument-id (fx- 2 rests))
                               '()
                               (%procedure%)
                               kons
                               knil
                               clist1-clists))
                   (macro-fail-check-proper-list
                    (argument-id (fx+ 2 rests))
                    ((%procedure%) kons knil . clist1-clists)))
               r))))

    (let ((rests (primitive (cdrs clist1-clists))))
      (macro-if-checks
       (if (and (fixnum? rests) (fx> rests 0))
           (macro-fail-check-list
            (argument-id (fx+ 2 rests))
            ((%procedure%) kons knil . clist1-clists))
           (fold-n* knil clist1-clists rests))
       (fold-n* knil clist1-clists rests))))

  (define (argument-id i)
    (if (fx= i 3) '(3 . clist1) i))

  (if (null? clists)
      (fold-1 clist1)
      (fold-n (cons clist1 clists))))

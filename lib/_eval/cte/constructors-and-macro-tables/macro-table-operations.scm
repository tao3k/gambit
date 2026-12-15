
(define (##cte-macro-table-copy tbl)
  (let* ((slots (##vector-ref tbl 0))
         (len (##vector-length slots))
         (new-slots (##make-vector len #f)))
    (##subvector-move! slots 0 len new-slots 0)
    (##vector new-slots (##vector-ref tbl 1))))

(define (##cte-macro-table-ref tbl name)
  (let* ((slots (##vector-ref tbl 0))
         (len (##vector-length slots))
         (cap-mask (##fx- (##fxarithmetic-shift-right len 1) 1))
         (step-mask (##fx- len 2)))
    (let loop ((i (##fxarithmetic-shift-left
                   (##fxand (##symbol-hash name) cap-mask)
                   1)))
      (let ((k (##vector-ref slots i)))
        (cond ((##eq? k name)
               (##vector-ref slots (##fx+ i 1)))
              ((##not k)
               #f)
              (else
               (loop (##fxand (##fx+ i 2) step-mask))))))))

(define (##cte-macro-table-insert-slots! slots name descr)
  (let* ((len (##vector-length slots))
         (cap-mask (##fx- (##fxarithmetic-shift-right len 1) 1))
         (step-mask (##fx- len 2)))
    (let loop ((i (##fxarithmetic-shift-left
                   (##fxand (##symbol-hash name) cap-mask)
                   1)))
      (let ((k (##vector-ref slots i)))
        (cond ((##eq? k name)
               (##vector-set! slots (##fx+ i 1) descr)
               #f)
              ((##not k)
               (##vector-set! slots (##fx+ i 1) descr)
               (##vector-set! slots i name)
               #t)
              (else
               (loop (##fxand (##fx+ i 2) step-mask))))))))

(define (##cte-macro-table-set! tbl name descr)
  (let ((slots (##vector-ref tbl 0)))
    (if (##cte-macro-table-insert-slots! slots name descr)
        (let ((count (##fx+ (##vector-ref tbl 1) 1))
              (len (##vector-length slots)))
          (##vector-set! tbl 1 count)
          (if (##fx>= (##fxarithmetic-shift-left count 2) len)
              (let ((new-slots (##make-vector (##fxarithmetic-shift-left len 1) #f)))
                (let loop ((i 0))
                  (if (##fx< i len)
                      (let ((k (##vector-ref slots i)))
                        (if k
                            (##cte-macro-table-insert-slots!
                             new-slots
                             k
                             (##vector-ref slots (##fx+ i 1))))
                        (loop (##fx+ i 2)))))
                (##vector-set! tbl 0 new-slots)))))))

(define (##cte-macro-table-for-each proc tbl)
  (let* ((slots (##vector-ref tbl 0))
         (len (##vector-length slots)))
    (let loop ((i 0))
      (if (##fx< i len)
          (let ((k (##vector-ref slots i)))
            (if k
                (proc k (##vector-ref slots (##fx+ i 1))))
            (loop (##fx+ i 2)))))))

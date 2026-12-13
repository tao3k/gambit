
(define-prim&proc (filter (pred procedure)
                          (list proper-list))
  (macro-filter (filter pred list) list x (macro-auto-force (pred x))))

(define-procedure (filter! (pred procedure)
                           (list proper-list))
  (macro-filter (filter! pred list) list x (macro-auto-force (pred x)))) ;; no optimization due to continuations

(define-prim&proc (remove (pred procedure)
                          (list proper-list))
  (macro-filter (remove pred list) list x (not (macro-auto-force (pred x)))))

(define-procedure (remove! (pred procedure)
                           (list proper-list))
  (macro-filter (remove! pred list) list x (not (macro-auto-force (pred x))))) ;; no optimization due to continuations

(define-prim&proc (remq (x    object)
                        (list proper-list))
  (macro-filter (remq x list) list elem (not (eq? x elem))))

(begin

(define-macro (macro-partition)
  '(macro-force-vars (list)
     (let loop ((probe list) (rev-in '()) (rev-out '()))
       (if (pair? probe)
           (let ((x (car probe)))
             (if (macro-auto-force (pred x))
                 (loop (macro-auto-force (cdr probe)) (cons x rev-in) rev-out)
                 (loop (macro-auto-force (cdr probe)) rev-in (cons x rev-out))))
           (macro-check-proper-list-null* probe list '(2 . list) ((%procedure%) pred list)
             (values (reverse rev-in) ;; reverse! unusable due to continuations
                     (reverse rev-out)))))))


(define-prim&proc (partition (pred procedure)
                             (list proper-list))
  (macro-partition))

(define-prim&proc (partition! (pred procedure) (list proper-list))
  (macro-partition)) ;; no optimization due to continuations

)

(define-prim&proc (delete (x    object)
                          (list proper-list)
                          (=    procedure (primitive equal?)))
  ;; TODO: don't put third parameter in error messages when it is absent
  (macro-filter (delete x list =) list elem (not (macro-auto-force (= x elem)))))

(define-procedure (delete! (x    object)
                           (list proper-list)
                           (=    procedure (primitive equal?)))
  ;; TODO: don't put third parameter in error messages when it is absent
  (macro-filter (delete! x list =) list elem (not (macro-auto-force (= x elem))))) ;; no optimization due to continuations

;;;----------------------------------------------------------------------------

(define ##allow-length-mismatch? #t)

(define (##allow-length-mismatch?-set! x)
  (set! ##allow-length-mismatch? x))

(define-primitive (proper-list-length (list list))
  (let loop ((list list) (n 0))
    (macro-force-vars (list)
      (cond ((pair? list)
             (loop (cdr list) (fx+ n 1)))
            ((null? list)
             n)
            (else
             #f))))) ;; return #f when argument is a dotted list

(define-primitive (cars (lists proper-list)
                        (end   proper-list))

  (define (cars lists end) ;; assumes lists is a list of pairs
    (if (pair? lists)
        (let ((list1 (car lists)))
          (macro-force-vars (list1)
            (cons (car list1)
                  (cars (cdr lists) end))))
        end))

  (cars lists end))

(define-primitive (cdrs (lists proper-list))

  ;; This procedure computes (map cdr lists) and also checks for
  ;; special cases, such as one of the elements not being a pair.
  ;; The return value r depends on the case.  Here are the cases when
  ;; ##allow-length-mismatch? is #f:
  ;;
  ;; 1) r = () : lists is ()
  ;;
  ;; 2) r is a pair : all the elements of lists are pairs
  ;;
  ;; 3) r = #f : lists is not () and all the elements of lists are ()
  ;;
  ;; 4) r is a fixnum > 0 : at least one of the elements of lists is neither
  ;;                        () or a pair and the element at index r-1 is
  ;;                        the first such element
  ;;
  ;; 5) r is a fixnum < 0 : the elements of lists are a mix of () and pairs
  ;;                        and the element at index -r-1 is the first ()
  ;;                        (this case only happens when
  ;;                        ##allow-length-mismatch? is #f)

  (define (cdrs lists)
    (if (pair? lists)
        (let* ((tail (cdrs (cdr lists)))
               (list1 (car lists)))
          (macro-force-vars (list1)
            (cond ((pair? list1)
                   (cond ((fixnum? tail)
                          (if (fx< tail 0)
                              (fx- tail 1)
                              (fx+ tail 1)))
                         ((not tail)
                          (if ##allow-length-mismatch?
                              #f
                              -2)) ;; element at index 1 is ()
                         (else ;; () or pair
                          (cons (cdr list1) tail))))
                  ((null? list1)
                   (cond ((fixnum? tail)
                          (if (fx< tail 0)
                              -1 ;; element at index 0 is ()
                              (fx+ tail 1)))
                         ((pair? tail)
                          (if ##allow-length-mismatch?
                              #f
                              -1)) ;; element at index 0 is ()
                         (else ;; () or #f
                          #f)))
                  (else
                   1)))) ;; element at index 0 is not () or a pair
        '()))

  (cdrs lists))

(define-primitive (map (proc  procedure)
                       (list1 proper-list)
                       (lists proper-list) ...)

  (define (map-1 list1)

    (define (map-1* lst1)
      (if (pair? lst1)
          (let* ((result (proc (car lst1)))
                 (tail (map-1* (cdr lst1))))
            (cons result tail))
          '()))

    (map-1* list1))

  (define (map-n list1-lists)

    (define (map-n lsts)
      (let ((rests (primitive (cdrs lsts))))
        (if (pair? rests)
            (let* ((args (primitive (cars lsts '())))
                   (result (apply proc args))
                   (tail (map-n rests)))
              (cons result tail))
            '())))

    (map-n list1-lists))

  (if (null? lists)
      (map-1 list1)
      (map-n (cons list1 lists))))


(define-primitive (memq (obj  object)
                        (list proper-list))
  (let loop ((probe list))
    (if (pair? probe)
        (if (eq? obj (car probe))
            probe
            (loop (cdr probe)))
        #f)))

(define-procedure (memq (obj  object)
                        (list proper-list))
  (let loop ((probe list))
    (macro-force-vars (probe)
      (if (pair? probe)
          (let ((y (car probe)))
            (macro-force-vars (y)
              (if (eq? obj y)
                  probe
                  (loop (cdr probe)))))
          (macro-check-proper-list-null* probe list '(2 . list) ((%procedure%) obj list)
            #f)))))

(define-primitive (memv (obj  object)
                        (list proper-list))
  (let loop ((probe list))
    (if (pair? probe)
        (if (let ()
              (declare (generic)) ;; avoid fixnum specific eqv?
              (eqv? obj (car probe)))
            probe
            (loop (cdr probe)))
        #f)))

(define-procedure (memv (obj  object)
                        (list proper-list))
  (let loop ((probe list))
    (macro-force-vars (probe)
      (if (pair? probe)
          (let ((y (car probe)))
            (macro-force-vars (y)
              (if (let ()
                    (declare (generic)) ;; avoid fixnum specific eqv?
                    (eqv? obj y))
                  probe
                  (loop (cdr probe)))))
          (macro-check-proper-list-null* probe list '(2 . list) ((%procedure%) obj list)
            #f)))))

(define-primitive (member (obj     object)
                          (list    proper-list)
                          (compare procedure (primitive equal?)))
  (let loop ((probe list))
    (if (pair? probe)
        (if (compare obj (car probe))
            probe
            (loop (cdr probe)))
        #f)))

(define-procedure (member (obj     object)
                          (list    proper-list)
                          (compare procedure (primitive equal?)))
  (let loop ((probe list))
    (macro-force-vars (probe)
      (if (pair? probe)
          (let ((y (car probe)))
            (if (compare obj y)
                probe
                (loop (cdr probe))))
          (macro-check-proper-list-null* probe list '(2 . list) ((%procedure%) obj list %compare) ;; need to use %compare to avoid showing a third argument when none was given
            #f)))))

;; ##assq defined in _kernel.scm

(define-procedure (assq (obj   object)
                        (alist pair-list))
  (let loop ((probe alist))
    (macro-force-vars (probe)
      (if (pair? probe)
          (let ((couple (car probe)))
            (macro-force-vars (couple)
              (macro-check-pair-list-pair couple '(2 . alist) ((%procedure%) obj alist)
                (let ((y (car couple)))
                  (macro-force-vars (y)
                    (if (eq? obj y)
                        couple
                        (loop (cdr probe))))))))
          (macro-check-proper-list-null* probe alist '(2 . alist) ((%procedure%) obj alist)
            #f)))))

(define-primitive (assv (obj   object)
                        (alist pair-list))
  (let loop ((probe alist))
    (if (pair? probe)
        (let ((couple (car probe)))
          (if (let ()
                (declare (generic)) ;; avoid fixnum specific eqv?
                (eqv? obj (car couple)))
              couple
              (loop (cdr probe))))
        #f)))

(define-procedure (assv (obj   object)
                        (alist pair-list))
  (let loop ((probe alist))
    (macro-force-vars (probe)
      (if (pair? probe)
          (let ((couple (car probe)))
            (macro-force-vars (couple)
              (macro-check-pair-list-pair couple '(2 . alist) ((%procedure%) obj alist)
                (let ((y (car couple)))
                  (macro-force-vars (y)
                    (if (let ()
                          (declare (generic)) ;; avoid fixnum specific eqv?
                          (eqv? obj y))
                        couple
                        (loop (cdr probe))))))))
          (macro-check-proper-list-null* probe alist '(2 . alist) ((%procedure%) obj alist)
            #f)))))

(define-primitive (assoc (obj     object)
                         (alist   pair-list)
                         (compare procedure (primitive equal?)))
  (let loop ((probe alist))
    (if (pair? probe)
        (let ((couple (car probe)))
          (if (compare obj (car couple))
              couple
              (loop (cdr probe))))
        #f)))

(define-procedure (assoc (obj     object)
                         (alist   pair-list)
                         (compare procedure (primitive equal?)))
  (let loop ((probe alist))
    (macro-force-vars (probe)
      (if (pair? probe)
          (let ((couple (car probe)))
            (macro-force-vars (couple)
              (macro-check-pair-list-pair couple '(2 . alist) ((%procedure%) obj alist %compare) ;; need to use %compare to avoid showing a third argument when none was given
                (let ((y (car couple)))
                  (if (compare obj y)
                      couple
                      (loop (cdr probe)))))))
          (macro-check-proper-list-null* probe alist '(2 . alist) ((%procedure%) obj alist %compare) ;; need to use %compare to avoid showing a third argument when none was given
            #f)))))

(define-primitive (assoc-string-equal? (str   string)
                                       (alist pair-list))
  (let loop ((probe alist))
    (if (pair? probe)
        (let ((couple (car probe)))
          (if (primitive (string-equal? str (car couple)))
              couple
              (loop (cdr probe))))
        #f)))

(define-macro (macro-filter prim-call list-var var test-expr)
  (let ((list-var-param
         (cons (- (length prim-call) (length (memq list-var prim-call)))
               list-var))
        (%call
         (cons '(%procedure%)
               (map (lambda (sym)
                      (string->symbol (string-append "%" (symbol->string sym))))
                    (cdr prim-call)))))
    `(let ()

       (define (filter-recursive probe)
         (if (pair? probe)
             (let ((rest (macro-auto-force (cdr probe)))
                   (,var (car probe)))
               (if ,test-expr
                   (let ((tail (filter-recursive rest)))
                     (macro-if-checks
                      (and tail (if (eq? tail rest) probe (cons ,var tail)))
                      (if (eq? tail rest) probe (cons ,var tail))))
                   (filter-recursive rest)))
             (macro-if-checks
              (and (null? probe) '())
              '())))

       (macro-if-checks
        (if (or (pair? ,list-var) (null? ,list-var))
            (or (filter-recursive ,list-var)
                (macro-fail-check-proper-list ',list-var-param ,%call))
            (macro-fail-check-list ',list-var-param ,%call))
        (filter-recursive ,list-var)))))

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

(define-procedure (map (proc  procedure)
                       (list1 proper-list)
                       (lists proper-list) ...)

  (define (map-1 list1)

    (define (map-1* lst1)
      (macro-force-vars (lst1)
        (if (pair? lst1)
            (let* ((result (proc (car lst1)))
                   (tail (map-1* (cdr lst1))))
              (macro-if-checks
               (and tail
                    (cons result tail))
               (cons result tail)))
            (macro-if-checks
             (if (null? lst1)
                 '()
                 #f)
             '()))))

    (macro-if-checks
     (if (null? list1)
         '()
         (if (pair? list1)
             (let ((result (map-1* list1)))
               (or result
                   (macro-fail-check-proper-list
                    '(2 . list1)
                    ((%procedure%) proc list1))))
             (macro-fail-check-list
              '(2 . list1)
              ((%procedure%) proc list1))))
     (map-1* list1)))

  (define (map-n list1-lists)

    (define (map-n* lsts rests)
      (if (not rests)
          '()
          (if (pair? rests)
              (let* ((args (primitive (cars lsts '())))
                     (result (apply proc args))
                     (tail (map-n* rests (primitive (cdrs rests)))))
                (macro-if-checks
                 (if (fixnum? tail)
                     tail
                     (cons result tail))
                 (cons result tail)))
              (macro-if-checks
               rests
               '()))))

    (let ((rests (primitive (cdrs list1-lists))))
      (macro-if-checks
       (if (and (fixnum? rests) (fx> rests 0))
           (macro-fail-check-list
            (argument-id (fx+ 1 rests))
            ((%procedure%) proc . list1-lists))
           (let ((result (map-n* list1-lists rests)))
             (if (fixnum? result)
                 (if (fx< result 0)
                     (primitive (raise-length-mismatch-exception
                                 (argument-id (fx- 1 result))
                                 '()
                                 (%procedure%)
                                 proc
                                 list1-lists))
                     (macro-fail-check-proper-list
                      (argument-id (fx+ 1 result))
                      ((%procedure%) proc . list1-lists)))
                 result)))
       (map-n* list1-lists rests))))

  (define (argument-id i)
    (if (fx= i 2) '(2 . list1) i))

  (if (null? lists)
      (map-1 list1)
      (map-n (cons list1 lists))))

(define-primitive (for-each (proc  procedure)
                            (list1 proper-list)
                            (lists proper-list) ...)

  (define (for-each-1 lst1)
    (if (pair? lst1)
        (begin
          (proc (car lst1))
          (for-each-1 (cdr lst1)))
        (void)))

  (define (for-each-n list1-lists)

    (define (for-each-n lsts)
      (let ((rests (primitive (cdrs lsts))))
        (if (pair? rests)
            (begin
              (apply proc (primitive (cars lsts '())))
              (for-each-n rests))
            (void))))

    (for-each-n list1-lists))

  (if (null? lists)
      (for-each-1 list1)
      (for-each-n (cons list1 lists))))

(define-procedure (for-each (proc  procedure)
                            (list1 proper-list)
                            (lists proper-list) ...)

  (define (for-each-1 lst1)
    (macro-force-vars (lst1)
      (if (pair? lst1)
          (begin
            (proc (car lst1))
            (for-each-1 (cdr lst1)))
          (macro-check-proper-list-null* lst1 list1 '(2 . list1) ((%procedure%) proc list1)
            (void)))))

  (define (for-each-n list1-lists)

    (define (for-each-n* lsts rests)
      (if (not rests)
          (void)
          (if (pair? rests)
              (begin
                (apply proc (primitive (cars lsts '())))
                (for-each-n* rests (primitive (cdrs rests))))
              (macro-if-checks
               (if (fx< rests 0)
                   (primitive (raise-length-mismatch-exception
                               (argument-id (fx- 1 rests))
                               '()
                               (%procedure%)
                               proc
                               list1-lists))
                   (macro-fail-check-proper-list
                    (argument-id (fx+ 1 rests))
                    ((%procedure%) proc . list1-lists)))
               (void)))))

    (let ((rests (primitive (cdrs list1-lists))))
      (macro-if-checks
       (if (and (fixnum? rests) (fx> rests 0))
           (macro-fail-check-list
            (argument-id (fx+ 1 rests))
            ((%procedure%) proc . list1-lists))
           (for-each-n* list1-lists rests))
       (for-each-n* list1-lists rests))))

  (define (argument-id i)
    (if (fx= i 2) '(2 . list1) i))

  (if (null? lists)
      (for-each-1 list1)
      (for-each-n (cons list1 lists))))

;;;----------------------------------------------------------------------------

;; R4RS Scheme procedures:

(define-primitive (list-tail (list proper-list)
                             (k    index))
  (let loop ((x list) (i k))
    (if (fx< 0 i)
        (loop (cdr x) (fx- i 1))
        x)))

(define-procedure (list-tail (list proper-list)
                             (k    index))
  (let loop ((x list) (i k))
    (if (fx< 0 i)
        (macro-force-vars (x)
          (macro-if-checks
           (if (pair? x)
               (loop (cdr x) (fx- i 1))
               (macro-check-proper-list-null* x list '(1 . list) ((%procedure%) list k)
                 (primitive (raise-range-exception '(2 . k) (%procedure%) list k))))
           (loop (cdr x) (fx- i 1))))
        x)))

;;;----------------------------------------------------------------------------

;; SRFI-1 procedures:

(define-prim&proc (xcons (d object)
                         (a object))
  (cons a d))


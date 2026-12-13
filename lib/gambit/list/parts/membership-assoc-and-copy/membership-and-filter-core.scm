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

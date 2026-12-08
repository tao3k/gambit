
(define (targ-apply-fold-s flo? name0 name1 name2 . maybe-name2constyx)
  (let* ((name2consty
          (if (pair? maybe-name2constyx)
              (car maybe-name2constyx)
              name2))
         (name2constx
          (if (and (pair? maybe-name2constyx) (pair? (cdr maybe-name2constyx)))
              (cadr maybe-name2constyx)
              name2))
         (fixnum32?
          (and (pair? maybe-name2constyx)
               (pair? (cdr maybe-name2constyx))
               (pair? (cddr maybe-name2constyx))
               (caddr maybe-name2constyx))))
    (targ-apply-fold #t flo? name0 name1 name2 name2consty name2constx fixnum32?)))

(define (targ-apply-fold-u flo? name0 name1 name2 . maybe-name2constyx)
  (let* ((name2consty
          (if (pair? maybe-name2constyx)
              (car maybe-name2constyx)
              name2))
         (name2constx
          (if (and (pair? maybe-name2constyx) (pair? (cdr maybe-name2constyx)))
              (cadr maybe-name2constyx)
              name2))
         (fixnum32?
          (and (pair? maybe-name2constyx)
               (pair? (cdr maybe-name2constyx))
               (pair? (cddr maybe-name2constyx))
               (caddr maybe-name2constyx))))
    (targ-apply-fold #f flo? name0 name1 name2 name2consty name2constx fixnum32?)))

(define (targ-apply-fold proc-safe? flo? name0 name1 name2 name2consty name2constx fixnum32?)
  (let ((generator
         (targ-apply-fold-generator flo? name0 name1 name2 name2consty name2constx fixnum32?)))
    (if flo?
      (targ-apply-alloc
        (lambda (n) 0) ; targ-apply-alloc accounts for space for flonum result
        proc-safe?
        #f ;; side-effects?
        #t ;; flo-result?
        generator)
      (targ-setup-inlinable-proc
        proc-safe?
        #f ;; side-effects?
        #f ;; flo-result?
        generator))))

(define (targ-apply-ifjump proc-safe? name0 name1 name2 . maybe-name2constyx)
  (let* ((name2consty
          (if (pair? maybe-name2constyx)
              (car maybe-name2constyx)
              name2))
         (name2constx
          (if (and (pair? maybe-name2constyx) (pair? (cdr maybe-name2constyx)))
              (cadr maybe-name2constyx)
              name2))
         (fixnum32?
          (and (pair? maybe-name2constyx)
               (pair? (cdr maybe-name2constyx))
               (pair? (cddr maybe-name2constyx))
               (caddr maybe-name2constyx)))
         (apply-generator
          (lambda (opnds sn)
            (if (not (pair? opnds))
                (list name0)
                (let* ((o1 (car opnds))
                       (o1-code (targ-opnd o1)))
                  (if (not (pair? (cdr opnds)))
                      (list name1 o1-code)
                      (let* ((o2 (cadr opnds))
                             (o2-code (targ-opnd o2)))
                        (list
                         (cond ((and (obj? o2)
                                     (or (not fixnum32?)
                                         (targ-fixnum32? (obj-val o2))))
                                name2consty)
                               ((and (obj? o1)
                                     (or (not fixnum32?)
                                         (targ-fixnum32? (obj-val o1))))
                                name2constx)
                               (else
                                name2))
                         o1-code
                         o2-code)))))))
         (ifjump-generator
          (lambda (opnds loc sn)
            (let ((x (apply-generator opnds sn)))
              (if loc
                  (cons (string-append (car x) "_NOTFALSEP")
                        (cons (targ-loc-opnd loc)
                              (cdr x)))
                  (list "NOTFALSEP" x))))))

    (lambda (prim)
      ((targ-setup-inlinable-proc
        proc-safe?
        #f ;; side-effects?
        #f ;; flo-result?
        apply-generator)
       prim)
      ((targ-setup-test-proc
        proc-safe?
        #f
        #t ;; optimizable in apply-ifjump
        ifjump-generator)
       prim))))

(define (targ-apply-simpflo-s flo? name)
  (targ-apply-simpflo #t flo? name))

(define (targ-apply-simpflo-u flo? name)
  (targ-apply-simpflo #f flo? name))

(define (targ-apply-simpflo proc-safe? flo? name) ; prim. with flonum result
  (targ-apply-alloc
    (lambda (n) 0) ; targ-apply-alloc accounts for space for flonum result
    proc-safe?
    #f ;; side-effects?
    #t ;; flo-result?
    (targ-apply-simp-generator flo? #f name)))

(define (targ-apply-simpflo2-s flo? name1 name2)
  (targ-apply-simpflo2 #t flo? name1 name2))

(define (targ-apply-simpflo2-u flo? name1 name2)
  (targ-apply-simpflo2 #f flo? name1 name2))

(define (targ-apply-simpflo2 proc-safe? flo? name1 name2) ; 1 or 2 arg prim. with flonum result
  (targ-apply-alloc
    (lambda (n) 0) ; targ-apply-alloc accounts for space for flonum result
    proc-safe?
    #f ;; side-effects?
    #t ;; flo-result?
    (lambda (opnds sn)
      (if (= (length opnds) 1)
        (targ-apply-simp-gen opnds flo? name1)
        (targ-apply-simp-gen opnds flo? name2)))))

(define (targ-apply-simpflo3-s name)
  (targ-apply-simpflo3 #t name))

(define (targ-apply-simpflo3-u name)
  (targ-apply-simpflo3 #f name))

(define (targ-apply-simpflo3 proc-safe? name); 3 arg prim. whose last arg is a flonum
  (targ-setup-inlinable-proc
    proc-safe?
    #t ;; side-effects?
    #f ;; flo-result?
    (lambda (opnds sn)
      (let* ((arg1 (targ-opnd (car opnds)))
             (arg2 (targ-opnd (cadr opnds)))
             (arg3 (targ-opnd* (caddr opnds) 'flonum)))
        (list name arg1 arg2 arg3)))))

(define (targ-apply-simpbig-s name)
  (targ-apply-simpbig #t name))

(define (targ-apply-simpbig-u name)
  (targ-apply-simpbig #f name))

(define (targ-apply-simpbig proc-safe? name) ; prim. with 32 or 64 bit bignum result
  (targ-apply-alloc
    (lambda (n) (targ-s8vector-space (* (quotient targ-max-adigit-width 8) 3))) ; space for 2^64-1 including 64 bit alignment  ;;;;;;;;;;ugly code!
    proc-safe?
    #f ;; side-effects?
    #f ;; flo-result?
    (lambda (opnds sn)
      (targ-apply-simp-gen opnds #f name))))

(define (targ-ifjump-fixflonums? flo?)
  (targ-setup-test-proc*
    #t ;; proc-safe?
    #f ;; flo?
    #f ;; not optimizable in apply-ifjump
    (lambda (opnds loc fs)
      (let ((opnds
             (keep (lambda (opnd)
                     ;; TODO: be smarter when constant is known to be not the right type
                     (not (and (obj? opnd)
                               (if flo?
                                   (targ-flonum? (obj-val opnd))
                                   (targ-fixnum32? (obj-val opnd))))))
                   opnds)))
        (if (pair? opnds)
            (let loop ((opnds (cdr opnds))
                       (expr (list (case flo?
                                     ((flonum)  "FLONUMSP1")
                                     ((iflonum) "IFLONUMSP1")
                                     (else      "FIXNUMSP1"))
                                   (targ-opnd (car opnds)))))
              (if (pair? opnds)
                  (loop (cdr opnds)
                        (list (case flo?
                                ((flonum)  "FLONUMSP2")
                                ((iflonum) "IFLONUMSP2")
                                (else      "FIXNUMSP2"))
                              expr
                              (targ-opnd (car opnds))))
                  (list (case flo?
                          ((flonum)  "FLONUMSP")
                          ((iflonum) "IFLONUMSP")
                          (else      "FIXNUMSP"))
                        expr)))
            1)))))

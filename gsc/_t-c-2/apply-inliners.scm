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

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-setup-test-proc* proc-safe? args-flo? optimizable? generator)
  (targ-setup-test-proc-with-se
    proc-safe?
    args-flo?
    optimizable?
    #f
    generator))

(define (targ-setup-test-proc-with-se proc-safe? args-flo? optimizable? side-effects? generator)
  (lambda (prim)
    ((targ-setup-test-proc
       proc-safe?
       args-flo?
       optimizable?
       generator)
     prim)
    ((targ-setup-inlinable-proc
       proc-safe?
       side-effects?
       #f ;; flo-result?
       (lambda (opnds sn)
         (list "BOOLEAN" (generator opnds #f sn))))
     prim)))

(define (targ-primitive-safety-check prim proc-safe?)
  ;; The ## operations with C inliners specify their own argument checking.
  ;; Their inlining does not require an unsafe caller.
  ;; Specialization of ordinary procedures to unchecked ## operations remains
  ;; guarded by the safety declaration in _prims.scm.
  (let ((name (proc-obj-name prim)))
    (cond ((and (>= (string-length name) 2)
                (char=? (string-ref name 0) #\#)
                (char=? (string-ref name 1) #\#))
           (lambda (env) #t))
          ((procedure? proc-safe?)
           proc-safe?)
          (else
           (lambda (env)
             (or proc-safe?
                 (not (safe? env))))))))

(define (targ-setup-test-proc proc-safe? args-flo? optimizable? generator)
  (lambda (prim)
    (proc-obj-testable?-set!
     prim
     (targ-primitive-safety-check prim proc-safe?))
    (proc-obj-test-set!
     prim
     (vector
      args-flo?
      (lambda (not? opnds loc fs)
        (let ((test (generator opnds loc fs)))
          (if not?
              (list "NOT" test)
              test)))
      optimizable?))))

(define (targ-ifjump-simp-generator flo? name)
  (lambda (opnds loc fs)
    (targ-ifjump-simp-gen opnds loc flo? name)))

(define (targ-ifjump-simp-gen opnds loc flo? name)
  (let loop ((l opnds) (args '()))
    (if (pair? l)
      (let ((opnd (car l)))
        (loop (cdr l)
              (cons (targ-opnd* opnd flo?)
                    args)))
      (cons name (reverse args)))))

(define (targ-ifjump-fold-generator flo? name)
  (lambda (opnds loc fs)
    (targ-ifjump-fold-gen opnds loc flo? name)))

(define (targ-ifjump-fold-gen opnds loc flo? name)

  (define (multi-opnds opnds)
    (let* ((opnd1 (car opnds))
           (opnd2 (cadr opnds))
           (opnd1* (targ-opnd* opnd1 flo?))
           (opnd2* (targ-opnd* opnd2 flo?))
           (r (list name opnd1* opnd2*)))
      (if (pair? (cddr opnds))
        (list "AND" r (multi-opnds (cdr opnds)))
        r)))

  (cond ((or (not (pair? opnds))
             (not (pair? (cdr opnds))))
         1)
        (else
         (multi-opnds opnds))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-setup-inlinable-proc* proc-safe? generator)
  (lambda (prim)
    ((targ-setup-test-proc
       proc-safe?
       #f ;; safe to assume that arguments are not all flonums
       #f ;; not optimizable in apply-ifjump
       (lambda (opnds loc fs)
         (list "NOTFALSEP" (generator opnds fs))))
     prim)
    ((targ-setup-inlinable-proc
      proc-safe?
      #f ;; side-effects?
      #f ;; flo-result?
      generator)
     prim)))

(define (targ-setup-inlinable-proc proc-safe? side-effects? flo-result? generator)
  (lambda (prim)
    (proc-obj-inlinable?-set!
      prim
      (targ-primitive-safety-check prim proc-safe?))
    (proc-obj-inline-set!
      prim
      (lambda (opnds loc sn)
        (if loc ; result is needed?
          (if (eq? side-effects? #t) ; generator generates a statement?
            (let ((x (generator opnds sn)))
              (targ-emit
                (if (eqv? (car opnds) loc)
                  x
                  (list 'seq x (targ-loc loc (targ-opnd (car opnds)))))))
            (let* ((sn* (targ-sn-loc loc sn))
                   (box-flo? (and flo-result?
                                  (not (and targ-fp-cache-enabled?
                                            (or (reg? loc) (stk? loc)))))))
              (if box-flo?
                (targ-heap-reserve-and-check
                  (* (+ 1 (length opnds)) targ-flonum-space)
                  #t
                  (targ-sn-opnds opnds sn*)))
              (let ((x (generator opnds sn*)))
                (if box-flo?
                  (let ((extra (* (length opnds) targ-flonum-space)))
                    (set! targ-proc-heap-reserved
                          (- targ-proc-heap-reserved extra))
                    (set! targ-proc-flo-reserved
                          (- targ-proc-flo-reserved extra))))
                (targ-emit
                  (if flo-result?
                    (targ-loc-flo loc x sn*)
                    (targ-loc loc x))))))
          (if side-effects? ; only generate code for side-effect
            (let ((x (generator opnds sn)))
              (targ-emit
                (if (eq? side-effects? 'expr) (list "EXPR" x) x)))))))))

(define (targ-setup-inlinable-proc-io-fast-path proc-safe? name)
  (lambda (prim)
    (proc-obj-inlinable?-set!
      prim
      (targ-primitive-safety-check prim proc-safe?))
    (proc-obj-inline-set!
      prim
      (lambda (opnds loc sn)
        (targ-emit
         (cons name (map (lambda (opnd) (targ-opnd opnd)) opnds)))
        (if loc ; result is needed?
            (targ-emit
             (targ-loc loc '("temp"))))))))

(define (targ-apply-simp-generator flo? ssb-space name)
  (lambda (opnds sn)
    (let* ((eff-name
            (if (and ssb-space
                     (pair? opnds)
                     (targ-fresh-young-mutator-macro? name)
                     (targ-fresh-young-loc? (car opnds)))
                (string-append name "_INIT")
                name))
           (code (targ-apply-simp-gen opnds flo? eff-name)))
      (if #f ;;;;ssb-space  ;;TODO:should check whether using the SSB is necessary
          (let ((code2 (append code (list targ-proc-ssb-reserved))))
            (targ-ssb-reserve ssb-space)
            code2)
          code))))

(define (targ-apply-simp-gen opnds flo? name)
  (let loop ((l opnds) (args '()))
    (if (pair? l)
      (let ((opnd (car l)))
        (loop (cdr l)
              (cons (targ-opnd* opnd flo?)
                    args)))
      (cons name (reverse args)))))

(define (targ-apply-fold-generator flo? name0 name1 name2 name2consty name2constx fixnum32?)
  (lambda (opnds sn)
    (targ-apply-fold-gen opnds flo? name0 name1 name2 name2consty name2constx fixnum32?)))

(define (targ-apply-fold-gen opnds flo? name0 name1 name2 name2consty name2constx fixnum32?)
  (if (not (pair? opnds))
      (list name0)
      (let* ((o (car opnds))
             (o-code (targ-opnd* o flo?)))
        (if (not (pair? (cdr opnds)))
            (list name1 o-code)
            (let loop ((lst (cdr opnds))
                       (r-code o-code)
                       (r-obj? (and (obj? o)
                                    (or (not fixnum32?)
                                        (targ-fixnum32? (obj-val o))))))
              (if (pair? lst)
                  (let* ((opnd (car lst))
                         (opnd-code (targ-opnd* opnd flo?)))
                    (loop (cdr lst)
                          (list
                           (cond ((and (obj? opnd)
                                       (or (not fixnum32?)
                                           (targ-fixnum32? (obj-val opnd))))
                                  name2consty)
                                 (r-obj?
                                  name2constx)
                                 (else
                                  name2))
                           r-code
                           opnd-code)
                          #f))
                  r-code))))))


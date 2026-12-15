
;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-setup-test-proc* proc-safe? args-flo? optimizable? generator)
  (lambda (prim)
    ((targ-setup-test-proc
       proc-safe?
       args-flo?
       optimizable?
       generator)
     prim)
    ((targ-setup-inlinable-proc
       proc-safe?
       #f ;; side-effects?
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
            (let ((sn* (targ-sn-loc loc sn)))
              (let ((x (generator opnds sn*)))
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
    (let ((code (targ-apply-simp-gen opnds flo? name)))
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

;;;----------------------------------------------------------------------------

(define (targ-jump-inline name jump-inliner)
  (let ((prim (targ-get-prim-info name)))
    (proc-obj-jump-inlinable?-set! prim (lambda (env) #t))
    (proc-obj-jump-inline-set! prim jump-inliner)))

(define (targ-emit-jump-inline name safe? nb-args)
  (let* ((pc (targ-jump-info nb-args))
         (fs (pcontext-fs pc)))
    (for-each (lambda (x)
                (let ((opnd (cdr x)))
                  (targ-opnd
                   (if (stk? opnd)
                     (make-stk (+ targ-proc-fp (- (stk-num opnd) fs)))
                     opnd))))
              (cdr (pcontext-map pc)))
    (targ-emit
     (list (string-append "JUMP_" name (number->string nb-args))
           (list (if safe? "JUMPSAFE" "JUMPNOTSAFE"))))))


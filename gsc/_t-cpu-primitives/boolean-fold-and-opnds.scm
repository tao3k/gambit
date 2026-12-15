(define (foldl-boolean-prim reduce-1 end-value
          #!key (allowed-opnds '(reg))
                (empty-val #t))
  (lambda (cgc result-action args)
    ;; The difference between a function and an inlined function is that the
    ;; arguments for the inlined function are unrolled while they are placed in
    ;; a list as the last argument of the function.
    (if (then-return? result-action)
      ;; Is a function.
      #f ;; Todo
      ;; Is inlined.
      (cond
        ;; Empty case
        ((null? args)
          (am-return-const cgc result-action empty-val))
        ;; General case
        (else
          (am-return-boolean cgc result-action
            (lambda (true-label false-label)
              (for-each
                (lambda (opnd)
                  ;; Mov car args if necessary
                  (load-if-necessary cgc allowed-opnds opnd
                    (lambda (arg)
                      (reduce-1 cgc arg true-label false-label))))
                args)

              (if end-value
                (am-jmp true-label)
                (am-jmp false-label)))))))))

;; ***** Primitives - High level instructions - Utils

(define (with-result-opnd cgc result-action args
          #!key fun
          (commutative #f)
          (allowed-opnds '(reg int mem))
          (default-opnd #f))

  (define (use-loc loc in-args?)
    (if (and loc (member (opnd-type loc) allowed-opnds))
      (fun loc in-args?)
      (get-free-register cgc args
        (lambda (reg)
          (fun reg #f)))))

  (define (use-extra-reg loc)
    (get-free-register cgc args
      (lambda (reg)
        (fun reg #f))))

  (cond
    ((then-jump? result-action)
      (if (and
            (then-jump-move? result-action)
            (not (member (then-jump-store-location result-action) args)))
        (use-loc (then-jump-store-location result-action) #f)
        (use-loc default-opnd #t)))
    ((then-move? result-action)
      (let* ((mov-loc (then-move-store-location result-action))
             (not-in-args (= 0 (count mov-loc args)))
             (once-in-args (= 1 (count mov-loc args))))
        (cond
          ;; We can rearrange the expression to remove redundant move
          ((and once-in-args commutative)
            (use-loc mov-loc #t))
          ;; We can overwrite mov-loc.
          (not-in-args
            (use-loc mov-loc #f))
          (default-opnd
            (use-loc default-opnd #f))
          (else
            (use-extra-reg mov-loc)))))
    ((then-return? result-action)
      ;; We can rearrange the expression to remove redundant move
      (cond
        ((and commutative (= 1 (count (get-register cgc 1) args)))
          (use-loc (get-register cgc 1) #t))
        ((= 0 (count (get-register cgc 1) args))
          (use-loc (get-register cgc 1) #f))
        (default-opnd
          (use-loc default-opnd #t))
        (else
          (use-extra-reg (get-register cgc 1)))))
    ((then-nothing? result-action)
      (get-free-register cgc args (lambda (reg) (fun reg #f))))
    (else
      (compiler-internal-error "with-result-opnd - Unknown result-action" result-action))))

(define (check-nargs-if-necessary cgc result-action nargs
          #!key (optional-args-values '()) (rest? #f))
  (if (then-return? result-action)
    (am-check-nargs
      cgc
      (then-return-label result-action)
      (get-fun-fs cgc nargs)
      nargs
      optional-args-values
      rest?
      (lambda (fun-label)
        (put-entry-point-label cgc
          fun-label
          (then-return-prim-name result-action) #f
          nargs #f)))))

(define (call-with-nargs args fun)
  (apply fun args))

(define (const-nargs-prim nargs extra-regs-count allowed-opnds-lst fun)
  (lambda (cgc result-action args)
    (check-nargs-if-necessary cgc result-action nargs)
    (load-multiple-if-necessary cgc allowed-opnds-lst args
      (lambda opnds
        (get-multiple-free-registers cgc extra-regs-count opnds
          (lambda regs
            (apply fun (append (list cgc result-action args) opnds regs))))))))

;; ***** Primitives - Basic primitives (##Identity and ##not)

(define **identity-primitive
  (const-nargs-prim 1 0 any-opnds
    (lambda (cgc result-action args arg1)
      (am-return-opnd cgc result-action arg1))))

(define **not-primitive
  (const-nargs-prim 1 0 '((reg mem))
    (lambda (cgc result-action args arg1)
      (am-if-eq cgc arg1 (make-obj-opnd #f)
        (lambda (cgc) (am-return-const cgc result-action #t))
        (lambda (cgc) (am-return-const cgc result-action #f))
        #f
        (get-word-width-bits cgc)))))

(define **void-primitive
  (const-nargs-prim 0 0 '(())
    (lambda (cgc result-action args)
      (am-return-const cgc result-action #!void))))

(define **eof-object-primitive
  (const-nargs-prim 0 0 '(())
    (lambda (cgc result-action args)
      (am-return-const cgc result-action #!eof))))

(define **eof-object?-primitive
  (const-nargs-prim 1 0 (list (lambda (_) #t))
    (lambda (cgc result-action args arg1)
      (am-if-eq cgc arg1 (make-obj-opnd #!eof)
        (lambda (cgc) (am-return-const cgc result-action #t))
        (lambda (cgc) (am-return-const cgc result-action #f))
        #f
        (get-word-width-bits cgc)))))

(define **null?-primitive
  (const-nargs-prim 1 0 (list (lambda (_) #t))
    (lambda (cgc result-action args arg1)
      (am-if-eq cgc arg1 (make-obj-opnd '())
        (lambda (cgc) (am-return-const cgc result-action #t))
        (lambda (cgc) (am-return-const cgc result-action #f))
        #f
        (get-word-width-bits cgc)))))

(define **eq?-primitive
  (const-nargs-prim 2 0 '((reg)) ; XXX
    (lambda (cgc result-action args arg1 arg2)
      (am-if-eq cgc arg1 arg2
        (lambda (cgc) (am-return-const cgc result-action #t))
        (lambda (cgc) (am-return-const cgc result-action #f))
        #f
        (get-word-width-bits cgc)))))

(define **fxzero?-primitive
  (const-nargs-prim 1 0 '((reg mem)) ; XXX
    (lambda (cgc result-action args arg1)
      (am-if-eq cgc arg1 (make-obj-opnd 0)
        (lambda (cgc) (am-return-const cgc result-action #t))
        (lambda (cgc) (am-return-const cgc result-action #f))
        #f
        (get-word-width-bits cgc)))))

;; ***** Primitives - Default Primitives - Memory read/write/test

(define (object-read-prim desc opers #!optional (width #f))
  (if (imm-desc? desc)
      (compiler-internal-error "Object isn't a reference"))

  (const-nargs-prim 1 0 '((reg))
    (lambda (cgc result-action args obj-opnd)
      (let* ((width (if width width (get-word-width cgc)))
             (header-offset (header-offset (desc-type desc) width)))
        (for-each
          (lambda (op)
            (let ((offset (+ (* width (if (eq? op 'a) 2 1)) header-offset)))
              (am-mov cgc obj-opnd (opnd-with-offset obj-opnd offset))))
          (reverse opers))
        (am-return-opnd cgc result-action obj-opnd)))))

;; Header is index 0
(define (object-set-prim desc index #!optional (width #f))
  (if (imm-desc? desc)
      (compiler-internal-error "Object isn't a reference"))

  (const-nargs-prim 2 0 '((reg))
    (lambda (cgc result-action args obj-opnd new-val)
      (let* ((width (if width width (get-word-width cgc)))
             (header-offset (header-offset (desc-type desc) width))
             (total-offset (+ (* width index) header-offset))
             (mem-location (opnd-with-offset obj-opnd total-offset)))
        (am-mov cgc mem-location new-val (* 8 width))))))

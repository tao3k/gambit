(define symkey-switch-as-if-cascade-limit #f)
(set! symkey-switch-as-if-cascade-limit 20)

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-gen-jump opnd ret nb-args poll? check next-lbl)

  (define safe? (eq? check #t))

  (if ret ;; a return address needs to be passed?
      (begin
        (if (eqv? opnd return-addr-reg) ;; destination in location of ret addr?
            (let ((spare-reg (make-reg (+ (targ-nb-arg-regs) 1))))
              (targ-emit
               (targ-loc spare-reg (targ-opnd opnd)))
              (set! opnd spare-reg)))
        (targ-emit
         (targ-loc return-addr-reg (targ-opnd (make-lbl ret))))))

  (let ((continue-sb?
         (and targ-superblock-exit?
              (not ret)
              (not nb-args)
              (lbl? opnd)
              (not (targ-end-of-block-checks-needed? poll?)))))
    (set! targ-superblock-entry? continue-sb?)
    (if (not continue-sb?)
        (targ-update-fr targ-proc-entry-frame)))

  (let ((inlined
         (and (obj? opnd)
              (proc-obj? (obj-val opnd))
              nb-args
              (let* ((proc (obj-val opnd))
                     (jump-inliner (proc-obj-jump-inline proc)))
                (and jump-inliner
                     (jump-inliner nb-args poll? safe?))))))
    (if (not inlined)
      (let* ((fs (frame-size targ-proc-exit-frame))
             (sn (targ-sn-opnd opnd fs))
             (set-nargs (if nb-args (list "SET_NARGS" nb-args) #f)))

        (targ-end-of-block-checks poll? sn)

        (targ-emit
         (targ-adjust-stack fs))

        (cond ((lbl? opnd)
               (let ((n (lbl-num opnd)))
;;                 (targ-repr-exit-block! (if nb-args #f n))
                 (if (and next-lbl (= next-lbl n)) ; fall through?
                   (targ-emit set-nargs)
                   (targ-emit
                     (list 'seq
                           set-nargs
                           (list "GOTO" (targ-ref-lbl-goto n)))))))
              ((and (obj? opnd)
                    (proc-obj? (obj-val opnd))
                    nb-args)
               (let* ((proc (obj-val opnd))
                      (x (targ-use-prc proc #f)))
;;                 (targ-repr-exit-block! #f)
                 (if (not x)
                     (compiler-internal-error
                      "targ-gen-jump, unknown procedure" (proc-obj-name proc))
                     (if (and (not (proc-obj-code proc))
                              (proc-obj-primitive? proc))
                         (if (targ-arg-check-avoidable? proc nb-args)
                             (let ((direct-gfn
                                    (targ-demand-direct-fixed-prim proc nb-args)))
                               (if direct-gfn
                                   (targ-emit
                                    (list "JUMPPRMFIXED_DIRECT"
                                          set-nargs
                                          x
                                          direct-gfn))
                                   (targ-emit
                                    (list "JUMPPRMFIXED"
                                          set-nargs
                                          x))))
                             (targ-emit
                              (list "JUMPPRM"
                                    set-nargs
                                    x)))
                         (let* ((unique-name (targ-unique-name proc))
                                (host (targ-c-id-host unique-name)))
                           (if (targ-arg-check-avoidable? proc nb-args)
                               (targ-emit
                                (list "JUMPINTFIXED"
                                      set-nargs
                                      x
                                      (targ-make-glbl "" unique-name)
                                      host))
                               (targ-emit
                                (list 'seq
                                      set-nargs
                                      (list "JUMPINTHOST"
                                            '("NOTHING")
                                            x
                                            (targ-make-glbl 0 unique-name)
                                            host)))))))))
              ((glo? opnd)
;;               (targ-repr-exit-block! #f)
               (let ((name (glo-name opnd)))
                 (targ-wr-reg (+ (targ-nb-arg-regs) 1))
                 (targ-emit
                  (list (cond ((eq? check 'fixed) "JUMPGLOFIXED")
                              (safe? "JUMPGLOSAFE")
                              (else "JUMPGLONOTSAFE"))
                        (if nb-args set-nargs '("NOTHING"))
                        (targ-use-glo name #f)
                        (targ-c-id-glo (symbol->string name))))))
              (else
;;               (targ-repr-exit-block! #f)
               (targ-emit
                (if nb-args
                    (begin
                      (targ-wr-reg (+ (targ-nb-arg-regs) 1))
                      (list (if safe? "JUMPGENSAFE" "JUMPGENNOTSAFE")
                            set-nargs
                            (targ-opnd opnd)))
                    (list "JUMPRET"
                          (targ-opnd opnd))))))

;;        (targ-repr-end-block!)
))))

(define (targ-fixed-arity proc)
  (let ((x (proc-obj-call-pat proc)))
    (and (pair? x) (null? (cdr x)) (car x))))

(define (targ-arg-check-avoidable? proc nb-args)
  (let ((arity (targ-fixed-arity proc)))
    (and arity (= arity nb-args))))

;;;----------------------------------------------------------------------------


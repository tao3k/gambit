
;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-gen-close parms sn)

  (define (close parms* sn*)
    (if (pair? parms*)

      (let* ((parm (car parms*))
             (lbl (closure-parms-lbl parm))
             (loc (closure-parms-loc parm))
             (opnds (closure-parms-opnds parm))
             (sn** (targ-sn-opnds opnds sn*)))
        (close (cdr parms*) (targ-sn-loc loc sn**))
        (let* ((x (targ-opnd loc))
               (elements (map targ-opnd opnds))
               (n (length elements)))
          (targ-emit
            (list "BEGIN_SETUP_CLO" n x (targ-ref-lbl-val lbl)))
          (for-each-index (lambda (elem i)
                            (targ-emit
                              (list "ADD_CLO_ELEM" i elem)))
                          elements)
          (targ-emit
            (list "END_SETUP_CLO" n))))

      (begin

        (targ-heap-reserve-and-check
          (apply +
                 (map (lambda (parm)
                        (targ-closure-space
                          (length (closure-parms-opnds parm))))
                      parms))
          #f
          sn*)

        (for-each (lambda (parm)
                    (let ((loc (closure-parms-loc parm))
                          (opnds (closure-parms-opnds parm)))
                      (targ-emit
                        (targ-loc loc (list "ALLOC_CLO" (targ-c-unsigned-long (length opnds)))))))
                  parms))))

  (close (reverse parms) sn)

  (targ-heap-reserve-and-check 0 #f sn))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-gen-ifjump test opnds loc not? true-lbl false-lbl poll? next-lbl)
  (let ((x (proc-obj-test test)))
    (if x

      (let ((args-flo? (vector-ref x 0))
            (proc (vector-ref x 1)))

        (define (gen-if not? branch-lbl fall-lbl)
          (let* ((fs (frame-size targ-proc-exit-frame))
                 (sn (targ-sn-opnds opnds (targ-sn-loc loc fs))))
            (targ-admit-write-group sn)
            (if (or (not args-flo?)
                    (begin
                      (targ-update-fr targ-proc-exit-frame)
                      (targ-end-of-block-checks-needed? poll?)))
              (begin
                (targ-update-fr targ-proc-entry-frame)
                (targ-end-of-block-checks poll? sn)))
            (targ-emit
              (targ-adjust-stack fs))
            (targ-finish-write-group)
            (targ-emit
              (list "IF" (proc not? opnds loc fs)))
;;            (targ-repr-exit-block! branch-lbl)
            (if (and loc not?)
                (targ-emit
                 (targ-loc loc (targ-opnd (make-obj false-object)))))
            (targ-emit
              (list "GOTO" (targ-ref-lbl-goto branch-lbl)))
            (targ-emit
              '("END_IF"))
            (if (and loc (not not?))
                (targ-emit
                 (targ-loc loc (targ-opnd (make-obj false-object)))))
;;            (targ-repr-exit-block! fall-lbl)
            (if (not (eqv? fall-lbl next-lbl))
              (targ-emit
                (list "GOTO" (targ-ref-lbl-goto fall-lbl))))
;;            (targ-repr-end-block!)
))

        (let* ((test-fixflo?
                (cond ((or (eq? test **fixnum?-proc-obj)
                           (eq? test **fixnums?-proc-obj))
                       'fixnum)
                      ((or (eq? test **flonum?-proc-obj)
                           (eq? test **flonums?-proc-obj))
                       'flonum)
                      (else
                       #f)))
               (opnds-known-flo
                (and test-fixflo?
                     (map (lambda (opnd)
                            (and targ-fp-cache-enabled?
                                 (or (reg? opnd) (stk? opnd))
                                 (not (not (targ-fp-cache-probe opnd)))))
                          opnds)))
               (dest-lbl
                (case test-fixflo?
                  ((fixnum)
                   (and (memq #t opnds-known-flo)
                        (if not? true-lbl false-lbl)))
                  ((flonum)
                   (and (not (memq #f opnds-known-flo))
                        (if not? false-lbl true-lbl)))
                  (else
                   #f))))
          (if (and (not loc)
                   dest-lbl)

              (targ-gen-jump (make-lbl dest-lbl) #f #f poll? #f next-lbl)

              (if (eqv? true-lbl next-lbl)
                  (gen-if #t false-lbl true-lbl)
                  (gen-if #f true-lbl false-lbl)))))

      (compiler-internal-error
        "targ-gen-ifjump, unknown 'test'" test))))

(define (targ-end-of-block-checks-needed? poll?)
  (or poll?
      (> targ-proc-heap-reserved 0)
      (> targ-proc-ssb-reserved 0)))

(define (targ-end-of-block-checks poll? sn)
  (if targ-combine-checks? ;;TODO: remove when transition to combined checks

      (targ-check-conditions
       (and (> targ-proc-heap-reserved 0) 0);;;;;;TODO: 0?
       #f
       (and (> targ-proc-ssb-reserved 0) 0);;;;;;TODO: 0?
       poll?
       sn)

      (begin
        (if (> targ-proc-heap-reserved 0)
            (targ-check-conditions 0 (and (= targ-proc-heap-reserved targ-proc-flo-reserved) 0) #f #f sn))
        (if (> targ-proc-ssb-reserved 0)
            (targ-check-conditions #f #f 0 #f sn))
        (if poll?
            (targ-check-conditions #f #f #f #t sn)))))

(define (am-cond-return cgc result-action true-jmp false-jmp
          #!key true-opnd false-opnd)
  (define width (get-word-width-bits cgc))
  (let ((continue-label (make-unique-label cgc "continue" #f))
        (false-label (make-unique-label cgc "if-false" #f)))
    (cond
      ((then-jump? result-action)
        (let* ((true-dst (then-jump-true-location result-action))
               (false-dst (then-jump-false-location result-action)))
          (if (then-jump-move? result-action)
            (let* ((mov-loc (then-jump-store-location result-action))
                   (true-eq? (equal? mov-loc true-opnd))
                   (false-eq? (equal? mov-loc false-opnd)))
              (cond
                ((and true-dst false-dst true-eq?)
                  ;; We need to move false-opnd
                  (true-jmp cgc true-dst)
                  (am-mov cgc mov-loc false-opnd width)
                  (am-jmp cgc false-dst))
                ((and true-dst false-dst false-eq?)
                  ;; We need to move true-opnd
                  (false-jmp cgc false-dst)
                  (am-mov cgc mov-loc true-opnd width)
                  (am-jmp cgc true-dst))
                ((and true-dst false-dst)
                  ;; We need to move true-opnd and false-opnd
                  (false-jmp cgc false-label)
                  (am-mov cgc mov-loc true-opnd width)
                  (am-jmp cgc true-dst)

                  (am-lbl cgc false-label)
                  (am-mov cgc mov-loc false-opnd width)
                  (am-jmp cgc false-dst))

                ((and (not true-dst) false-dst true-eq?)
                  ;; We need to move false-opnd
                  (true-jmp cgc false-label)
                  (am-mov cgc mov-loc false-opnd width)
                  (am-jmp cgc false-dst)
                  (am-lbl cgc false-label))
                ((and (not true-dst) false-dst false-eq?)
                  ;; We need to move false-opnd
                  (false-jmp cgc false-dst)
                  (am-mov cgc mov-loc false-opnd width))
                ((and (not true-dst) false-dst)
                  ;; We need to move true-opnd and false-opnd
                  (true-jmp cgc false-label)
                  (am-mov cgc mov-loc false-opnd width)
                  (am-jmp cgc false-dst)

                  (am-lbl cgc false-label)
                  (am-mov cgc mov-loc true-opnd width))

                ((and true-dst (not false-dst) true-eq?)
                  ;; We need to move false-opnd
                  (true-jmp cgc true-dst)
                  (am-mov cgc mov-loc false-opnd width))
                ((and true-dst (not false-dst) false-eq?)
                  ;; We need to move false-opnd
                  (false-jmp cgc false-label)
                  (am-mov cgc mov-loc true-opnd width)
                  (am-jmp cgc true-dst)
                  (am-lbl cgc false-label))
                ((and true-dst (not false-dst))
                  ;; We need to move true-opnd and false-opnd
                  (false-jmp cgc false-label)
                  (am-mov cgc mov-loc true-opnd width)
                  (am-jmp cgc true-dst)

                  (am-lbl cgc false-label)
                  (am-mov cgc mov-loc false-opnd width))))
            (cond
              ((and true-dst false-dst)
                (true-jmp cgc true-dst)
                (am-jmp cgc false-dst))
              ((and (not true-dst) false-dst)
                (false-jmp cgc false-dst))
              ((and true-dst (not false-dst))
                (true-jmp cgc true-dst))))))

      ((then-move? result-action)
        (let ((mov-loc (then-move-store-location result-action)))
          (cond
            ((equal? mov-loc false-opnd)
              (false-jmp cgc false-label)
              (am-mov cgc mov-loc true-opnd width)
              (am-lbl cgc false-label))

            ((equal? mov-loc true-opnd)
              (true-jmp cgc false-label)
              (am-mov cgc mov-loc false-opnd width)
              (am-lbl cgc false-label))

            (else
              (true-jmp cgc false-label)
              (am-mov cgc mov-loc false-opnd width)
              (am-jmp cgc continue-label)

              (am-lbl cgc false-label)
              (am-mov cgc mov-loc true-opnd width)
              (am-lbl cgc continue-label)))))

      ((then-return? result-action)
        (let ((mov-loc (get-register cgc 1)))
          (cond
            ((equal? mov-loc false-opnd)
              (false-jmp cgc false-label)
              (am-mov cgc mov-loc true-opnd width)
              (am-lbl cgc false-label)
              (am-jmp cgc (get-register cgc 0)))

            ((equal? mov-loc true-opnd)
              (true-jmp cgc false-label)
              (am-mov cgc mov-loc false-opnd width)
              (am-lbl cgc false-label)
              (am-jmp cgc (get-register cgc 0)))

            (else
              (true-jmp cgc false-label)
              (am-mov cgc mov-loc false-opnd width)
              (am-jmp cgc (get-register cgc 0))

              (am-lbl cgc false-label)
              (am-mov cgc mov-loc true-opnd width)
              (am-jmp cgc (get-register cgc 0))))))

      ((then-nothing? result-action) #f) ; XXX

      (else
        (compiler-internal-error "am-cond-return - Unknown result-action" result-action)))))

(define (foldl-prim reduce-2+
          #!key (allowed-opnds '(reg))
                (allowed-opnds-accum '(reg))
                (start-value 'none)
                (start-value-null? #f)
                (reduce-1 #f)
                (commutative #f))

  (define (none? a) (equal? 'none a))

  (lambda (cgc result-action args)
    ;; The difference between a function and an inlined function is that the
    ;; arguments for the inlined function are unrolled while they are placed in
    ;; a list as the last argument of the function.
    (if (then-return? result-action)
      ;; Is a function.
      #f ;; Todo
      ;; Is inlined.
      (cond
        ((and (null? args) (none? start-value))
          (compiler-internal-error
            "foldl-prim - Prim doesn't have a start-value"))
        ;; Empty case
        ((null? args)
          (am-return-const cgc result-action start-value))
        ;; 1 argument case
        ((null? (cdr args))
          (with-result-opnd cgc result-action args
            commutative: commutative
            allowed-opnds: allowed-opnds-accum
            fun:
              (lambda (accum accum-in-args)
                (reduce-1 cgc accum (car args))
                (am-return-opnd cgc result-action accum))))
        ;; General case
        (else
          (with-result-opnd cgc result-action args
            commutative: commutative
            allowed-opnds: allowed-opnds-accum
            ;; Start-value is the identity value => Can skip it
            default-opnd: (if (or (not (none? start-value)) start-value-null?) (car args) #f)
            fun: (lambda (accum accum-in-args)
              (let ((new-args
                ;; Remove accum from args if accum is in opnd. Happens if commutative
                (if accum-in-args
                  (filter (lambda (opnd) (not (equal? accum opnd))) args)
                  ;; Remove first element as it's used to initialize accum
                  (if (or (none? start-value) start-value-null?)
                    (cdr args)
                    args))))

                ;; Initialize accum if necessary
                (if (not accum-in-args)
                  (cond
                    ((or (none? start-value) start-value-null?)
                      (am-mov cgc
                        accum (car args)
                        (get-word-width-bits cgc)))
                    ((not start-value-null?)
                      (am-mov cgc
                        accum (make-obj-opnd start-value)
                        (get-word-width-bits cgc)))
                    (else
                      (compiler-internal-error "foldl-prim : No start-value"))))

                ;; Fold over arguments
                (let loop ((loop-args new-args))
                  (if (not (null? loop-args))
                    ;; Mov car args if necessary
                    (begin
                      (load-if-necessary cgc allowed-opnds (car loop-args)
                        (lambda (arg)
                          (reduce-2+ cgc accum arg)))
                      (loop (cdr loop-args)))))

                (am-return-opnd cgc result-action accum)))))))))

(define (foldl-compare-prim reduce-2+
          #!key (allowed-opnds1 '(reg))
                (allowed-opnds2 '(reg))
                (reduce-1 #t) ;; Or can be function (Todo and necessary?)
                (empty-val #t)
                (commutative #f))
  (lambda (cgc result-action args)
    (define args-length (length args))

    ;; The difference between a function and an inlined function is that the
    ;; arguments for the inlined function are unrolled while they are placed in
    ;; a list as the last argument of the function.
    (if (then-return? result-action)
      ;; Is a function.
      #f ;; Todo
      ;; Is inlined.
      (cond
        ;; Empty case
        ((= 0 args-length)
          (am-return-const cgc result-action empty-val))
        ;; 1 argument case
        ((= 1 args-length)
          (am-return-const cgc result-action reduce-1))
        ((= 2 args-length)
          (load-if-necessary cgc allowed-opnds1 (car args)
            (lambda (arg1)
              (load-if-necessary cgc allowed-opnds2 (cadr args)
                (lambda (arg2)
                  (if (then-jump? result-action)
                    (reduce-2+ cgc arg1 arg2
                      (then-jump-true-location  result-action)
                      (then-jump-false-location result-action))
                    (am-return-boolean cgc result-action
                      (lambda (true-label false-label)
                        (reduce-2+ cgc arg1 arg2 true-label false-label)))))))))
        ;; General case
        (else
          (am-return-boolean cgc result-action
            (lambda (true-label false-label)
              (for-each
                (lambda (opnd2 opnd1)
                  (load-if-necessary cgc allowed-opnds1 opnd1
                    (lambda (arg1)
                      (load-if-necessary cgc allowed-opnds2 opnd2
                        (lambda (arg2)
                          (reduce-2+ cgc arg1 arg2 true-label false-label))))))
                (cdr args)
                args))))))))


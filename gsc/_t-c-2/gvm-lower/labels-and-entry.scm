;;;----------------------------------------------------------------------------

(define (targ-use-fused-entry-frame predecessor)
  (if (and targ-proc-fused-entry
           (eq? (car targ-proc-fused-entry) predecessor)
           (cdr targ-proc-fused-entry))
      (begin
        (set! targ-proc-entry-frame (cdr targ-proc-fused-entry))
        (set! targ-proc-fused-entry #f))
      (compiler-internal-error
        "targ-use-fused-entry-frame, missing or mismatched producer")))

(define (targ-gen-gvm-instr prev-gvm-instr gvm-instr next-gvm-instr sn)

  (define (next-lbl)
    (if (and next-gvm-instr
             (memq (label-type next-gvm-instr)
                   '(simple task-entry)))
        (label-lbl-num next-gvm-instr)
        #f))

  (set! targ-proc-instr gvm-instr)
  (set! targ-proc-instr-node
    (comment-get (gvm-instr-comment gvm-instr) 'node))
  (set! targ-proc-exit-frame
    (gvm-instr-frame gvm-instr))
  (set! targ-proc-entry-frame
    (and prev-gvm-instr (gvm-instr-frame prev-gvm-instr)))

;;  (write-gvm-instr gvm-instr (current-output-port))(newline);*************

  (if targ-track-scheme-option?
    (let* ((src (node-source targ-proc-instr-node))
           (x (locat-filename-and-line (and src (source-locat src))))
           (filename (car x))
           (line (cdr x)))
      (if (< 0 (string-length filename))
        (targ-emit
         (list 'line line filename)))))

  (case (gvm-instr-type gvm-instr)

    ((label)
     (set! targ-proc-kernel-role-label
           (and (memq (label-type gvm-instr) '(entry return))
                (label-lbl-num gvm-instr)))
     (set! targ-proc-entry-frame targ-proc-exit-frame)
     (targ-start-bb (frame-size targ-proc-exit-frame))
     (case (label-type gvm-instr)
       ((simple)
        (targ-gen-label-simple (label-lbl-num gvm-instr)
                               sn))
       ((entry)
        (targ-gen-label-entry (label-lbl-num gvm-instr)
                              (label-entry-nb-parms gvm-instr)
                              (label-entry-opts gvm-instr)
                              (label-entry-keys gvm-instr)
                              (label-entry-rest? gvm-instr)
                              (label-entry-closed? gvm-instr)
                              sn))
       ((return)
        (targ-gen-label-return (label-lbl-num gvm-instr)
                               sn))
       ((task-entry)
        (targ-gen-label-task-entry (label-lbl-num gvm-instr)
                                   sn))
       ((task-return)
        (targ-gen-label-task-return (label-lbl-num gvm-instr)
                                    sn))
       (else
        (compiler-internal-error
          "targ-gen-gvm-instr, unknown label type"))))

    ((apply)
     (if (targ-apply-ifjump-optimization? gvm-instr next-gvm-instr)
         (begin
           (if targ-proc-fused-entry
               (compiler-internal-error
                 "targ-gen-gvm-instr, unconsumed fused entry frame"))
           ;; The skipped apply has not written its virtual result. A retry
           ;; in the fused branch must describe the actual pre-apply roots.
           (set! targ-proc-fused-entry
                 (cons gvm-instr targ-proc-entry-frame)))
         (targ-gen-apply (apply-prim gvm-instr)
                         (apply-opnds gvm-instr)
                         (apply-loc gvm-instr)
                         sn)))

    ((copy)
     (targ-gen-copy (copy-opnd gvm-instr)
                    (copy-loc gvm-instr)
                    sn))

    ((close)
     (targ-gen-close (close-parms gvm-instr)
                     sn))

    ((ifjump)
     (let ((test (ifjump-test gvm-instr))
           (opnds (ifjump-opnds gvm-instr))
           (true (ifjump-true gvm-instr))
           (false (ifjump-false gvm-instr))
           (poll? (ifjump-poll? gvm-instr)))
       (if (targ-apply-ifjump-optimization? prev-gvm-instr gvm-instr)
           (begin
             (targ-use-fused-entry-frame prev-gvm-instr)
             (let ((not? (eq? test **not-proc-obj)))
             (targ-gen-ifjump (apply-prim prev-gvm-instr)
                              (apply-opnds prev-gvm-instr)
                              (apply-loc prev-gvm-instr)
                              not?
                              (if not? false true)
                              (if not? true false)
                              poll?
                              (next-lbl))))
           (targ-gen-ifjump test
                            opnds
                            #f ;; loc
                            #f ;; not?
                            true
                            false
                            poll?
                            (next-lbl)))))

    ((switch)
     (targ-gen-switch (switch-opnd gvm-instr)
                      (switch-cases gvm-instr)
                      (switch-default gvm-instr)
                      (switch-poll? gvm-instr)
                      (next-lbl)))

    ((jump)
     (targ-gen-jump (jump-opnd gvm-instr)
                    (jump-ret gvm-instr)
                    (jump-nb-args gvm-instr)
                    (jump-poll? gvm-instr)
                    (jump-safe? gvm-instr)
                    (next-lbl)))

    (else
     (compiler-internal-error
       "targ-gen-gvm-instr, unknown 'gvm-instr'" gvm-instr))))

(define (targ-apply-ifjump-optimization? gvm-instr1 gvm-instr2)

  ;; check for the pattern:
  ;;
  ;;    loc = (prim ...)         <- gvm-instr1
  ;;    if loc ...               <- gvm-instr2

  (and (eq? (gvm-instr-type gvm-instr1) 'apply)
       (eq? (gvm-instr-type gvm-instr2) 'ifjump)
       (let* ((prim (apply-prim gvm-instr1))
              (x (proc-obj-test prim)))
         (and x
              (vector-ref x 2))) ;; primitive optimizable in apply-ifjump
       (let ((test (ifjump-test gvm-instr2)))
         (or (eq? test **identity-proc-obj)
             (eq? test **not-proc-obj)))
       (let ((opnds (ifjump-opnds gvm-instr2)))
         (and (pair? opnds)
              (null? (cdr opnds))
              (eqv? (apply-loc gvm-instr1)
                    (car opnds))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-gen-label-simple lbl sn)
  (targ-emit-label-simp lbl)
  (targ-begin-fr)
;;  (targ-repr-begin-block! 'simple lbl)
)

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (targ-gen-label-entry lbl nb-parms opts keys rest? closed? sn)

  (let ((label-descr
         (debug-info-add!
          targ-debug-info-state
          targ-proc-instr-node
          '()
          targ-proc-exit-frame)))
    (if (= lbl targ-proc-entry-lbl)
      (begin
        (targ-emit-label-entry lbl nb-parms label-descr)
        (targ-ref-lbl-val lbl)
        (targ-ref-lbl-goto lbl))
      (let ((nb-closed (length (frame-closed targ-proc-exit-frame))));******
        (targ-emit-label-subproc lbl nb-parms (if closed? nb-closed -1) label-descr))))

  (let* ((nb-parms-except-rest
          (- nb-parms (if rest? 1 0)))
         (nb-keys
          (if keys (length keys) 0))
         (nb-req-and-opt
          (- nb-parms-except-rest nb-keys))
         (nb-opts
          (length opts))
         (nb-req
          (- nb-req-and-opt nb-opts))
         (lbl*
          (targ-ref-lbl-val lbl))
         (defaults
          (append opts (map cdr (or keys '())))))

    (define (make-key-descriptor)
      (let loop ((lst1 keys) (lst2 '()))
        (if (null? lst1)
          (list->vect (reverse lst2))
          (let ((key (car lst1)))
            (loop (cdr lst1)
                  (cons (obj-val (cdr key)) (cons (car key) lst2)))))))

    (define (dispatch-on-nb-args nb-args)
      (if (> nb-args nb-req-and-opt)

        (targ-emit
         (if keys
           (list (if rest?
                   (if (eq? rest? 'dsssl)
                       "GET_REST_KEY"
                       "GET_KEY_REST")
                   "GET_KEY")
                 lbl* nb-req nb-opts nb-keys
                 (targ-use-obj (make-key-descriptor)))
           (list (if rest? "GET_REST" "WRONG_NARGS")
                 lbl* nb-req nb-opts nb-keys)))

        (let ((nb-stacked (max 0 (- nb-args (targ-nb-arg-regs))))
              (nb-stacked* (max 0 (- nb-parms (targ-nb-arg-regs)))))

          (define (setup-parameter i)
            (if (<= i nb-parms)
              (let* ((rest (setup-parameter (+ i 1)))
                     (src-reg (- i nb-stacked))
                     (src (cond ((<= i nb-args)
                                 (cons 'r src-reg))
                                ((and rest? (= i nb-parms))
                                 '("NUL"))
                                (else
                                 (targ-use-obj
                                  (obj-val
                                   (list-ref defaults (- i nb-req 1))))))))
                (if (<= i nb-stacked*)
                  (begin
                    (if (<= i nb-args) (targ-rd-reg src-reg))
                    (targ-rd-fp)
                    (targ-wr-fp)
                    (cons (list "PUSH" src) rest))
                  (if (and (<= i nb-args) (= nb-stacked nb-stacked*))
                    rest
                    (let ((dst-reg (- i nb-stacked*)))
                      (if (<= i nb-args) (targ-rd-reg src-reg))
                      (targ-wr-reg dst-reg)
                      (cons (list 'set-r dst-reg src) rest)))))
              '()))

          (let ((x (setup-parameter (+ nb-stacked 1))))
            (targ-emit (list "IF_NARGS_EQ"
                             nb-args
                             (if (null? x) '("NOTHING") (cons 'seq x)))))

          (dispatch-on-nb-args (+ nb-args 1)))))

    (dispatch-on-nb-args nb-req)

    (if (= lbl targ-proc-entry-lbl)
      (targ-emit (list 'append
                       (list "DEF_GLBL"
                             (targ-make-glbl "" targ-proc-unique-name))
                       #\newline)))

    (targ-begin-fr)
;;    (targ-repr-begin-block! 'entry lbl)
))

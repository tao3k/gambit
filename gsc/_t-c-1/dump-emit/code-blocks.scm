
(define (targ-dump-cod obj split)
  (let* ((proc (car obj))
         (p (cdr obj))
         (name (proc-obj-name proc))
         (unique-name (targ-unique-name proc))
         (host (targ-c-id-host unique-name))
         (info (car p))
         (code (vector-ref info 0))
         (rd-res (vector-ref info 2))
         (wr-res (vector-ref info 3)))

    (define (def var val)
      (targ-define-prefix (list var))
      (targ-display " ")
      (targ-code val)
      (targ-line))

    (define (emit-host physical-host labels pieces next)
    (let ((host-lbl-count (length labels)))
    (def "PH_PROC" physical-host)
    (def "PH_LBL0" (caddr p))
    (if (> host-lbl-count 256)
      (begin
        (targ-display "#undef ___PH_ATTRS")
        (targ-line)
        (targ-display "#if defined(___OPTIMIZED_HOST_LIMIT) && ___OPTIMIZED_HOST_LIMIT > 0 && ")
        (targ-display host-lbl-count)
        (targ-display " > ___OPTIMIZED_HOST_LIMIT")
        (targ-line)
        (targ-display "#define ___PH_ATTRS ___GNUC_HOST_FUNCTION_ATTRIBUTES_UNOPTIMIZED")
        (targ-line)
        (targ-display "#else")
        (targ-line)
        (targ-display "#define ___PH_ATTRS ___GNUC_HOST_FUNCTION_ATTRIBUTES")
        (targ-line)
        (targ-display "#endif")
        (targ-line)))

    (targ-begin-cod rd-res wr-res
                    "BEGIN_P_COD" 'pd- 'pr- 'pw-
                    (list "BEGIN_P_HLBL_AT" host-lbl-count)
                    "DEF_P_HLBL_INTRO_AT" "DEF_P_HLBL" "END_P_HLBL"
                    (list obj) labels)

    (targ-code* '("BEGIN_P_SW"))

    (for-each
      (lambda (x)
        (if x
          (cond ((and (pair? x) (eq? (car x) 'label))
                 (let ((lbl (cdr x)))
                   (cond ((targ-lbl-val? lbl)
                          (targ-code*
                            (list "DEF_SLBL"
                                  (targ-lbl-num lbl)
                                  (targ-make-glbl (targ-lbl-num lbl)
                                                  unique-name))))
                         ((targ-lbl-goto? lbl)
                          (targ-code*
                            (list "DEF_GLBL"
                                  (targ-make-glbl (targ-lbl-num lbl)
                                                  unique-name)))))))
                ((and (pair? x)
                      (eq? (car x) 'line))
                 (set! targ-source-line-number (cadr x))
                 (set! targ-source-filename (caddr x)))
                ((and (pair? x)
                      (or (eq? (car x) 'append)
                          (eq? (car x) 'cell)))
                 (targ-code x))
                (else
                 (targ-display "   ")
                 (targ-code* x)))))
      pieces)

    (if next (targ-code* (list "JUMPEXT" (list "LBL" (targ-lbl-num next)))))

    (targ-track-source targ-line-number targ-filename)

    (targ-code* '("END_P_SW"))

    (targ-track-source #f #f)

    (targ-end-cod "END_P_COD")

    (if (> host-lbl-count 256)
      (begin
        (targ-display "#undef ___PH_ATTRS")
        (targ-line)
        (targ-display "#define ___PH_ATTRS ___GNUC_HOST_FUNCTION_ATTRIBUTES")
        (targ-line)))

    (targ-line)))

    (let ((labels (vector-ref info 1)))
      (cond
       ((targ-cfg-host-plan? split)
        (let loop ((hosts (vector-ref split 1)) (index 0))
          (if (pair? hosts)
              (begin
                (emit-host (targ-cfg-host-name host index)
                           (vector-ref (car hosts) 0)
                           (vector-ref (car hosts) 1)
                           #f)
                (loop (cdr hosts) (+ index 1))))))
       (split
        (emit-host host (keep (lambda (x) (not (eq? x (vector-ref split 0)))) labels)
                   (vector-ref split 2) #f)
        (emit-host (targ-return-host-name host) (list (vector-ref split 0))
                   (vector-ref split 1) (vector-ref split 3)))
       (else
        (emit-host host labels (stretchable-vector->list code) #f))))))

(define (targ-begin-cod rd-res wr-res beg decl rd wr
                        beg-hlbl def-hlbl-intro def-hlbl end-hlbl objs
                        #!optional (selected-labels #f))
  (let ((nb-res
         (max (stretchable-vector-length rd-res)
              (stretchable-vector-length wr-res))))

    (define (resource-set op1 op2 element?)
      (targ-define-prefix (cons op1 "ALL"))
      (set! targ-in-macro-definition? #t)
      (if (eq? op2 'd-)
          ;; D_ALL is expanded once by the selected physical C host. Scheme
          ;; procedures can share that host, so they cannot declare this local.
          (targ-display " ___WORD ___demand_attempt=0;"))
      (let loop ((i 0))
        (if (< i nb-res)
          (if (element? i)
            (begin
              (targ-code (targ-res-op i op2))
              (loop (+ i 1)))
            (loop (+ i 1)))))
      (set! targ-in-macro-definition? #f)
      (targ-line))

    (resource-set
      decl
      'd-
      (lambda (i) (or (stretchable-vector-ref rd-res i)
                      (stretchable-vector-ref wr-res i))))

    (resource-set
      rd
      'r-
      (lambda (i) (stretchable-vector-ref rd-res i)))

    (resource-set
      wr
      'w-
      (lambda (i) (stretchable-vector-ref wr-res i)))

    (targ-code* (list beg))

    (targ-code* (if (pair? beg-hlbl) beg-hlbl (list beg-hlbl)))

    (for-each
     (lambda (obj)
       (let* ((proc (car obj))
              (p (cdr obj))
              (name (proc-obj-name proc))
              (unique-name (targ-unique-name proc))
              (info (car p))
              (val-lbls (or selected-labels (vector-ref info 1))))
         (for-each
          (lambda (lbl)
            (if lbl
                (let ((x (targ-make-glbl (targ-lbl-num lbl)
                                         unique-name)))
                  (targ-code* (list def-hlbl x)))
                (targ-code* (list def-hlbl-intro))))
          (cons #f val-lbls))))
     objs)

    (targ-code* (list end-hlbl))))

(define (targ-end-cod end)
  (targ-code* (list end)))

(define (targ-dump-mod objs c-inits sym-list key-list)

  (define (def-mod-prm-glo kind)
    (for-each
     (lambda (obj)
       (let* ((proc (car obj))
              (p (cdr obj))
              (name (proc-obj-name proc)))
         (targ-code* (list kind
                           (targ-use-glo (string->symbol name) #f)
                           (targ-c-id-glo name)
                           (caddr p)))))
     objs))

  (targ-code* '("BEGIN_MOD_PRM"))

  (def-mod-prm-glo "DEF_MOD_PRM")

  (targ-code* '("END_MOD_PRM"))

  (targ-line)

  (targ-code* '("BEGIN_MOD_C_INIT"))

  (for-each
    (lambda (x)
      (targ-display x)
      (targ-line))
    c-inits)

  (targ-code* '("END_MOD_C_INIT"))

  (targ-line)

  (targ-code* '("BEGIN_MOD_GLO"))

  (def-mod-prm-glo "DEF_MOD_GLO")

  (targ-code* '("END_MOD_GLO"))

  (targ-line)

  (targ-code* '("BEGIN_MOD_SYM_KEY"))

  (for-each
    (lambda (s)
      (let ((name (symbol->string (car s))))
        (targ-code* (list "DEF_MOD_SYM"
                          (cdr s)
                          (targ-c-id-sym name)
                          (targ-c-string name)))))
    sym-list)

  (for-each
    (lambda (k)
      (let ((name (keyword-object->string (car k))))
        (targ-code* (list "DEF_MOD_KEY"
                          (cdr k)
                          (targ-c-id-key name)
                          (targ-c-string name)))))
    key-list)

  (targ-code* '("END_MOD_SYM_KEY")))

(define (targ-extract-primitives objs)
  (let loop ((objs objs) (prms '()))
    (if (pair? objs)
      (let ((obj (car objs)))
        (let ((proc (car obj)))
          (if (proc-obj-primitive? proc)
            (loop (cdr objs) (cons obj prms))
            (loop (cdr objs) prms))))
      (reverse prms))))


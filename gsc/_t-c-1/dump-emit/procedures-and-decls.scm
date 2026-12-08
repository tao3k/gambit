
(define (targ-dump-prc unit c-objs c-decls ofd-count)
  (let ((objs (targ-compilation-unit-procedures unit)))

  (if (pair? objs)
    (begin
      (targ-line)
      (for-each
       (lambda (obj)
         (let* ((proc (car obj))
                (p (cdr obj))
                (c-name (proc-obj-c-name proc)))
           (if c-name
               (targ-macro-definition (cons 'c-lbl- c-name) (caddr p)))))
       objs)))

  (if (pair? c-objs)
    (begin
      (targ-line)
      (let loop ((i 0) (lst c-objs))
        (if (pair? lst)
          (let ((x (car lst)))
            (targ-macro-definition (car x) (cdr x))
            (loop (+ i 1) (cdr lst)))))))

  (if (pair? c-decls)
    (begin
      (targ-line)
      (for-each
        (lambda (x)
          (targ-code x)
          (targ-line))
        c-decls)))

  (targ-line)

  (targ-begin-cod targ-module-rd-res targ-module-wr-res
                  "BEGIN_M_COD" 'md- 'mr- 'mw-
                  "BEGIN_M_HLBL" "DEF_M_HLBL_INTRO" "DEF_M_HLBL" "END_M_HLBL"
                  objs)

  (targ-line)

  (targ-code* '("BEGIN_M_SW"))

  (targ-line)

  (for-each (lambda (obj)
              (targ-dump-cod obj (targ-compilation-unit-return-host unit obj)))
            objs)

  (targ-code* '("END_M_SW"))

  (targ-end-cod "END_M_COD")

  (targ-line)

  (targ-code* '("BEGIN_LBL"))

  (let ((i 0))
    (for-each
     (lambda (obj)
       (let* ((proc (car obj))
              (c-name (proc-obj-c-name proc))
              (name (proc-obj-name proc))
              (unique-name (targ-unique-name proc))
              (host (targ-c-id-host unique-name))
              (p (cdr obj))
              (info (car p))
              (val-lbls (vector-ref info 1))
              (proc-info (vector-ref info 4)))
         (if (= i 0)
           (targ-display " ")
           (targ-display ","))
         (set! i (+ i 1))
         (targ-code* (list "DEF_LBL_INTRO"
                           host
                           (targ-heap-ref-obj
                            (and (proc-obj-primitive? proc)
                                 (string->symbol name)))
                           (targ-heap-ref-obj proc-info)
                           (length val-lbls)
                           (if c-name c-name 0)))
         (let ((emit-labels (lambda (split)
           (let loop ((labels val-lbls) (slot 1))
           (if (pair? labels)
               (let* ((lbl (car labels))
                      (class (vector-ref lbl 2))
                      (info (vector-ref lbl 3))
                      (cfg? (targ-cfg-host-plan? split))
                      (entry (and cfg? (table-ref (vector-ref split 2) lbl)))
                      (moved? (and split (not cfg?) (eq? lbl (vector-ref split 0))))
                      (physical-host (cond (cfg? (targ-cfg-host-name host (car entry)))
                                           (moved? (targ-return-host-name host))
                                           (else host)))
                      (physical-slot (cond (cfg? (cdr entry)) (moved? 1) (else slot))))
                 (targ-display ",")
                 (targ-code*
                  (case class
                    ((proc)
                     (let ((nb-params (vector-ref info 0))
                           (nb-closed (vector-ref info 1)))
                       (list "DEF_LBL_PROC_AT"
                             physical-host
                             nb-params
                             nb-closed
                             physical-slot)))
                    ((return)
                     (let ((kind (targ-frame-spec-kind info))
                           (fs (targ-frame-spec-stored-fs info))
                           (link (targ-frame-spec-link info))
                           (gc-map (targ-frame-spec-gc-map info)))
                       (list
                        "DEF_LBL_RET_AT"
                        physical-host
                        (list
                         (if (targ-frame-spec-out-of-line? info) "OFD" "IFD")
                         (case kind
                           ((internal) '("RETI"))
                           ((task)     '("RETT"))
                           (else       '("RETN")))
                         fs
                         link
                         (targ-c-hex gc-map))
                        physical-slot)))
                    (else
                     (compiler-internal-error
                      "targ-dump-prc, unknown label type"))))
                 (loop (cdr labels) (if moved? slot (+ slot 1)))))))))
           (emit-labels (targ-compilation-unit-return-host unit obj)))))
     objs))

  (targ-code* '("END_LBL"))

  (targ-dump-kernel-role-bindings objs)

  (targ-line)

  (if (> ofd-count 0)
    (begin
      (targ-code* '("BEGIN_OFD"))
      (let ((i 0))
        (for-each
         (lambda (obj)
           (let* ((p (cdr obj))
                  (info (car p)))
             (for-each
              (lambda (lbl)
                (let ((class (vector-ref lbl 2))
                      (info (vector-ref lbl 3)))
                  (if (eq? class 'return)
                    (let ((kind (targ-frame-spec-kind info))
                          (fs (targ-frame-spec-stored-fs info))
                          (link (targ-frame-spec-link info)))
                      (if (targ-frame-spec-out-of-line? info)
                        (begin
                          (if (= i 0)
                            (targ-display " ")
                            (targ-display ","))
                          (set! i (+ i 1))
                          (targ-code*
                           (list
                            "DEF_OFD"
                            (case kind
                              ((internal) '("RETI"))
                              ((task)     '("RETT"))
                              (else       '("RETN")))
                            fs
                            link))
                          (targ-vector-like-object-body
                           'gcmap
                           (targ-frame-spec-chunks info)
                           (lambda (x) (targ-c-hex-u32 x))
                           (quotient targ-max-word-size 4))))))))
              (vector-ref info 1))))
         objs))
      (targ-code* '("END_OFD"))
      (targ-line)))))

(define (targ-unique-name proc)

  (define (version n)
    (string-append "_V" (number->string n) "_"))

  (let* ((name (proc-obj-name proc))
         (state (table-ref targ-unique-name-table name #f)))
    (if state
        (or (table-ref (vector-ref state 3) proc #f)
            (let* ((count (vector-ref state 0))
                   (count+1 (+ count 1))
                   (unique-name (cons (version count+1) name)))
              (vector-set! state 0 count+1)
              (if (= count+1 2)
                  (targ-cell-set! (vector-ref state 1) (version 1)))
              (vector-set! state 2 unique-name)
              (table-set! (vector-ref state 3) proc unique-name)
              unique-name))
        (let* ((conflicts (make-table 'test: eq?))
               (cell (targ-make-cell "")) ;; for now use empty version
               (unique-name (cons cell name))
               (state (vector 1 cell unique-name conflicts)))
           (table-set! targ-unique-name-table name state)
           (table-set! conflicts proc unique-name)
           unique-name))))

(define (targ-last-unique-name proc)
  (let* ((name (proc-obj-name proc))
         (state (table-ref targ-unique-name-table name #f)))
    (vector-ref state 2)))

(define (targ-get-ofd-count objs)
  (let ((n 0))
    (for-each
     (lambda (obj)
       (let* ((p (cdr obj))
              (info (car p)))
         (for-each
          (lambda (lbl)
            (let ((class (vector-ref lbl 2))
                  (info (vector-ref lbl 3)))
              (if (eq? class 'return)
                (if (targ-frame-spec-out-of-line? info)
                  (set! n (+ n 1))))))
          (vector-ref info 1))))
     objs)
    n))

;;----------------------------- GVM proc encoding ------------------------------
;;------------------------------------------------------------------------------

(define (encode-procs cgc procs)
  (define procs2 (reachable-procs procs))

  (define (get-main-label)
    (let* ((main-proc (car procs2))
           (bb1 (car (get-code-list main-proc)))
           (instr (code-gvm-instr bb1)))
      (get-proc-label cgc main-proc (label-lbl-num instr))))

  (define (encode-proc proc)
    (codegen-context-current-proc-set! cgc proc)
    (codegen-context-label-struct-position-set! cgc 1)
    (let loop ((codes (get-code-list proc))
               (prev-code #f))
      (if (not (null? codes))
        (let ((code (car codes))
              (next-code (safe-car (safe-cdr codes))))
          (encode-gvm-instr cgc prev-code code next-code)
          (loop (cdr codes) code)))))

  (map encode-proc procs2)

  (am-place-extra-data cgc)

  (table-for-each
    (lambda (key val) (put-primitive-if-needed cgc key val))
    (codegen-context-primitive-labels-table cgc))

  (if (not (null? (get-delayed-actions cgc delayed-local-always-execute)))
    (compiler-internal-error "Delayed actions that should be executed not reachable"))
  (execute-delayed-actions cgc delayed-local-never-execute)
  (execute-delayed-actions cgc delayed-global)

  ;; specify value returned by create-procedure (i.e. procedure reference)
  (let ((main-lbl (lbl-opnd-label (get-main-label)))
        (offset (if (member (get-arch-name cgc) '(x86-32 x86-64)) 0 (type-tag 'subtyped))))
    (codegen-fixup-lbl! cgc main-lbl offset #f (get-word-width-bits cgc) 0 'main-lbl)))

;; Value is Pair (Label, optional Proc-obj)
(define (put-primitive-if-needed cgc key pair)
  (let* ((label-opnd (car pair))
         (proc (cdr pair))
         (proc-name (proc-obj-name proc))
         (prim-obj (get-primitive-object cgc (proc-obj-name proc)))
         ;; See asm-label-pos (Same but without error if undefined)
         (defined? (or (vector-ref (lbl-opnd-label label-opnd) 1) (not proc))))

    (if (not defined?)
      (begin
        (if prim-obj
          ;; Prim is defined in native backend
          (let* ((prim-fun (get-primitive-function prim-obj))
                 (arity (get-primitive-arity prim-obj))
                 (args (get-args-opnds cgc (get-fun-fs cgc arity) arity)))
            ; (put-entry-point-label cgc label-opnd proc-name #f 0 #f) ;; Place label in prim-fun
            (prim-fun cgc (then-return label-opnd proc-name) args))

          ;; Prim is defined in C
          ;; We simply passthrough to C. Has some overhead, but calling C has lots of overhead anyway
          (get-free-register cgc '()
            (lambda (reg)
              (put-entry-point-label cgc label-opnd proc-name #f 0 #f)
              (am-mov cgc reg (obj-opnd (string->symbol proc-name)))
              (am-mov cgc reg (mem-opnd reg (+ (* (get-word-width cgc) 2) -1)))
              (am-mov cgc reg (mem-opnd reg 0))
              (am-jmp cgc reg)

              (execute-delayed-actions cgc delayed-local-never-execute))))))))

;;  GVM Instruction Encoding

(define (encode-gvm-instr cgc prev-code code next-code)
  (let* ((gvm-instr (code-gvm-instr code))
         (instr-type (gvm-instr-type gvm-instr))
         (current-frame (gvm-instr-frame gvm-instr))
         (old-frame (codegen-context-frame cgc)))

    (codegen-context-current-code-set! cgc code)
    (codegen-context-frame-set! cgc current-frame)

    (if (equal? 'label instr-type)
      (begin
        (reset-registers-status cgc)
        (update-registers-status-from-frame cgc current-frame #f)))

    (case instr-type
      ((label)  (encode-label-instr  cgc prev-code code next-code))
      ((jump)   (encode-jump-instr   cgc prev-code code next-code))
      ((ifjump) (encode-ifjump-instr cgc prev-code code next-code))
      ((apply)  (encode-apply-instr  cgc prev-code code next-code))
      ((copy)   (encode-copy-instr   cgc prev-code code next-code))
      ((close)  (encode-close-instr  cgc prev-code code next-code))
      ((switch) (encode-switch-instr cgc prev-code code next-code))
      (else
        (compiler-error
          "encode-gvm-instr, unknown 'gvm-instr-type':" instr-type)))

    (update-registers-status-from-frame cgc current-frame old-frame)))

;;  Label Instruction Encoding

(define (table-find-label table index)
  (let loop ((lst (table->list table)))
    (if (null? lst)
      #f
      (let* ((val (cdr (car lst)))
             (label (car val))
             (val-index (cdr val)))
        (if (eq? val-index index)
          label
          (loop (cdr lst)))))))

(define (get-next-label cgc proc-name lbl-pos label)
  (let* ((procs-labels-table (codegen-context-proc-labels-table cgc))
          (proc-labels-table (table-ref procs-labels-table proc-name #f)))

    (if proc-labels-table
      (let ((lbl (table-find-label proc-labels-table lbl-pos)))
        (if lbl
          (lbl-opnd-label lbl)
          #f))
      (compiler-internal-error "Procedure " proc-name " doesn't have associated label table"))))

(define (get-fun-fs cgc arg-count)
  (let* ((target (codegen-context-target cgc))
         (nargs-in-regs (target-nb-arg-regs target)))
    (max 0 (- arg-count nargs-in-regs))))

;; Todo: Fix proc-name-sym invalid when placing primitives
(define (put-entry-point-label cgc label proc-name proc-info nargs closure?)
  (define label-struct-position (codegen-context-label-struct-position cgc))
  (define proc (codegen-context-current-proc cgc))
  (define parent-label (get-parent-proc-label cgc proc))
  (define width-bits (get-word-width-bits cgc))

  ;; Increment label struct position
  (codegen-context-label-struct-position-set! cgc (+ 1 label-struct-position))

  (asm-align cgc (get-word-width cgc))
  (codegen-fixup-obj! cgc (string->symbol proc-name) width-bits 0 'proc-name) ;; ##subprocedure-parent-name
  (codegen-fixup-obj! cgc proc-info width-bits 0 'proc-info)                  ;; ##subprocedure-parent-info
  (codegen-fixup-obj! cgc #f width-bits 0 'proc-nb-labels)                    ;; nb labels, Todo

  ;; next label struct
  (codegen-fixup-lbl-late! cgc
    (lambda ()
      (get-next-label cgc proc-name (+ 1 label-struct-position) label))
    #f width-bits 0
    'next-label-with-structure)
  ;; parent label struct
  (if parent-label
    (codegen-fixup-lbl! cgc (lbl-opnd-label parent-label) 0 #f width-bits 0 'parent-label)
    (am-data cgc width-bits 0))

  (codegen-fixup-handler! cgc '___lowlevel_exec width-bits 0)
  (am-data cgc width-bits (+ 6                               ;; PERM
                            (arithmetic-shift 14 head-type-tag-bits) ;; PROCEDURE
                            (* 256 (+ nargs                  ;; Number of arguments
                              (* 4096 (if closure? 1 0)))))) ;; Is closure?

  (codegen-fixup-lbl! cgc
    (lbl-opnd-label label)
    (if (member (get-arch-name cgc) '(x86-32 x86-64)) 0 (type-tag 'subtyped)) ; XXX object-tag?
    #f width-bits 0 'self-label) ;; self ptr

  ;; so that label reference has tag ___tSUBTYPED
  (if (member (get-arch-name cgc) '(x86-32 x86-64))
      (for-each
        (lambda (_) (am-data cgc 8 0))
        (iota (type-tag 'subtyped) 1)))

  (am-lbl cgc label))

;; Todo: Make sure ret-pos is valid when using this function
(define (put-return-point-label cgc label frame internal?)
  (define label-struct-position (codegen-context-label-struct-position cgc))
  (define proc (codegen-context-current-proc cgc))
  (define proc-name (proc-obj-name proc))
  (define proc-name-sym (string->symbol proc-name))
  (define proc-info #f)
  (define parent-label (get-parent-proc-label cgc proc))
  (define width-bits (get-word-width-bits cgc))

  (define (get-ret-pos vars)
    (pos-in-list 'ret (map var-name vars)))

  (define (build-gc-map slots live?)
    (let loop ((i 0) (2^i 1) (lst slots) (gc-map 0))
      (if (pair? lst)
        (let ((var (car lst)))
          (loop (+ i 1)
                (* 2^i 2)
                (cdr lst)
                (if (live? i var)
                  (+ gc-map 2^i)
                  gc-map)))
        gc-map)))

  (define (get-gc-map frame)
    (let* ((vars (reverse (frame-slots frame)))
           (gc-map (build-gc-map
              vars
              (lambda (i var) (frame-live? var frame)))))
      (+ 1                                             ;; RETN: 1
        (* 4 (- (frame-size frame) cpu-frame-reserve)) ;; frame size
        (* 128 (get-ret-pos vars)                      ;; link
        (* 4096 gc-map)))))                            ;; gc-map

  (define (align-fs fs)
    (* (quotient (+ fs (- cpu-frame-alignment 1))
                 cpu-frame-alignment)
      cpu-frame-alignment))

  (define (align-fs-without-reserve fs)
    (- (align-fs (+ fs cpu-frame-reserve))
      cpu-frame-reserve))

  (define (extend-vars l n)
    (cond ((= n 0) l)
          ((< n 0) (extend-vars (cdr l) (+ n 1)))
          (else    (extend-vars (cons empty-var l) (- n 1)))))

  (define (get-gc-map-internal frame)
    (let* ((nb-gvm-regs (get-gvm-reg-count cgc))
           (cfs (frame-size frame))
           (cfs-after-alignment (align-fs cfs))
           (regs (frame-regs frame))
           (return-var (make-temp-var 'return))
           (vars
              (append (reverse (extend-vars (frame-slots frame)
                                            (- cfs-after-alignment
                                               (frame-size frame))))
                      (reverse (extend-vars (reverse regs)
                                            (- nb-gvm-regs (length regs))))
                      (list return-var)
                      (extend-vars '()
                                    (let ((n (+ nb-gvm-regs 1)))
                                      (- (align-fs-without-reserve n) n)))))
          (gc-map (build-gc-map
            vars
            (lambda (i var)
              (or (frame-live? var frame)
                  (let ((j (- i cfs-after-alignment)))
                    (and (>= j 0) ; all saved GVM regs are live
                        (<= j nb-gvm-regs))))))))
      (+ 2                          ;; RETI : 2
        (* 4 cfs)                   ;; frame size
        (* 128 (get-ret-pos vars))  ;; link
        (* 4096 gc-map))))          ;; gc-map

  ;; Increment label struct position
  (codegen-context-label-struct-position-set! cgc (+ 1 label-struct-position))

  (asm-align cgc (get-word-width cgc))
  ;; Next label reference
  (codegen-fixup-lbl-late! cgc
    (lambda () (get-next-label cgc proc-name (+ 1 label-struct-position) label))
    #f width-bits 0 'next-label-with-structure)
  ;; Parent label reference
  (if parent-label
    (codegen-fixup-lbl! cgc (lbl-opnd-label parent-label) 0 #f width-bits 0 'parent-label)
    (am-data cgc width-bits 0))
  ;; Host Address
  (codegen-fixup-handler! cgc '___lowlevel_exec width-bits 0)
  ;; Header
  (am-data cgc width-bits (+ 6 (arithmetic-shift 15 head-type-tag-bits)))
  ;; Field 1: gc-map
  (am-data cgc width-bits (if internal? (get-gc-map-internal frame) (get-gc-map frame)))
  ;; so that label reference has tag ___tSUBTYPED
  (if (member (get-arch-name cgc) '(x86-32 x86-64))
      (for-each
        (lambda (_) (am-data cgc 8 0))
        (iota (type-tag 'subtyped) 1)))

  (am-lbl cgc label))

(define (encode-label-instr cgc prev-code code next-code)
  (let* ((gvm-instr (code-gvm-instr code))
         (frame (gvm-instr-frame gvm-instr))
         (fs (frame-size frame))
         (label-struct-position (codegen-context-label-struct-position cgc))
         (proc (codegen-context-current-proc cgc))
         (proc-name (proc-obj-name proc))
         (label-num (label-lbl-num gvm-instr))
         (label (get-proc-label cgc proc label-num)))

    (case (label-type gvm-instr)
      ((entry)
        (let ((narg (label-entry-nb-parms gvm-instr))
              (opts (label-entry-opts gvm-instr))
              (rest? (label-entry-rest? gvm-instr))
              (keys (label-entry-keys gvm-instr))
              (closure? (label-entry-closed? gvm-instr)))

              (am-check-nargs cgc label (frame-size frame) narg opts rest?
                (lambda (fun-label)
                  (set-proc-label-index cgc proc label label-struct-position)
                  (put-entry-point-label cgc label proc-name #f narg closure?)))

              (if closure?
                (let ((r4 (get-self-register cgc)))
                  (case (get-arch-name cgc)
                    ((x86-32) #f)
                    ((x86-64)
                      (x86-pop cgc r4)
                      (am-sub cgc r4 r4 (int-opnd 6)))
                    ((arm)
                      (compiler-internal-error "TODO: ARM not implemented"))
                    (else
                      (compiler-error "encode-label-instr, unknown arch")))))))

      ((return)
          (set-proc-label-index cgc proc label label-struct-position)
          (put-return-point-label cgc label frame #f))

      (else
        (am-lbl cgc label)))))

;; ***** (if)Jump instruction encoding

(define (get-next-label-type proc code)
  (let* ((bb-index (bb-lbl-num (code-bb code)))
         (next-bb (get-bb proc (+ 1 bb-index))))
    (if next-bb
      (bb-label-type next-bb)
      next-bb)))


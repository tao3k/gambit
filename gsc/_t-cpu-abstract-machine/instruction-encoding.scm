;;------------------------------------------------------------------------------
;;------------------------------ Default routines ------------------------------
;;------------------------------------------------------------------------------

(define (am-default-poll cgc frame)
  (let ((stack-trip (car (get-processor-state-field cgc 'stack-trip)))
        (temp1 (get-processor-state-field cgc 'temp1))
        (return-lbl1 (make-unique-label cgc "call-poll-handler"))
        (return-lbl2 (make-unique-label cgc "return-from-poll-handler"))
        (return-lbl3 (make-unique-label cgc "resume-execution")))

    (am-compare-jump cgc
      (mk-test (condition-lesser #f #t) (get-frame-pointer cgc) stack-trip)
      return-lbl1 #f)

    (am-lbl cgc return-lbl3)

    (add-delayed-action cgc 'poll delayed-local-never-execute
      (lambda ()
        ;; Jump to handler
        (am-lbl cgc return-lbl1)
        (am-mov cgc (car temp1) return-lbl2 (cdr temp1))
        (call-handler cgc 'handler_stack_limit frame return-lbl2)
        (am-jmp cgc return-lbl3)))))

;; Nargs passing
(define (am-default-set-nargs cgc arg-count)
  (let ((narg-field (get-processor-state-field cgc 'nargs)))
    (am-mov cgc (car narg-field) (int-opnd arg-count) (cdr narg-field))))

(define (am-default-check-nargs cgc fun-label fs arg-count optional-args-values rest? place-label-fun)
  (define error-label (make-unique-label cgc "narg-error" #f))

  ;; Error handler
  (let ((temp1-field (get-processor-state-field cgc 'temp1))
        (narg-field (get-processor-state-field cgc 'nargs))
        (error-handler (get-processor-state-field cgc 'handler_wrong_nargs))
        (rest-handler (get-processor-state-field cgc 'handler_get_rest)))
    (am-lbl cgc error-label)
    (am-mov cgc (car temp1-field) fun-label (cdr temp1-field))
    (am-jmp cgc (car error-handler))

    ;; Label struct before and label
    (place-label-fun fun-label)

    (if (not rest?)
      ;; Without rest argument
      (am-compare-jump cgc
        (mk-test condition-not-equal (car narg-field) (int-opnd arg-count))
        error-label #f
        (cdr narg-field))

      ;; With rest argument
      (let ((call-handler-lbl (make-unique-label cgc "call-rest-handler" #f))
            (return-from-handler-lbl (make-unique-label cgc "return-from-rest-handler" #f))
            (continue-lbl (make-unique-label cgc "continue" #f))
            (rest-arg (get-nth-arg cgc fs arg-count arg-count))
            (width (get-word-width cgc))
            (fp (get-frame-pointer cgc)))

        (am-compare-jump cgc
          (mk-test condition-not-equal (car narg-field) (int-opnd (- arg-count 1)))
          call-handler-lbl #f
          (cdr narg-field))
        ;; Case with 0 element
        (am-mov cgc rest-arg (obj-opnd '()) (get-word-width-bits cgc))
        (am-sub cgc fp fp (int-opnd width)) ;; Adjusts the frame pointer
        (am-jmp cgc continue-lbl)

        (am-lbl cgc call-handler-lbl)

        ;; Jump to return-from-handler-lbl if nargs < 0
        (am-compare-jump cgc
          (mk-test (condition-lesser #f #t) (car narg-field) (int-opnd 0))
          return-from-handler-lbl #f
          (cdr narg-field))

        ;; Jump to rest handler here
        (am-mov cgc (car temp1-field) fun-label (cdr temp1-field))
        (am-jmp cgc (car rest-handler))

        ;; Jump to continue after restoring flags
        (am-lbl cgc return-from-handler-lbl)
        (am-mov cgc (car narg-field) (int-opnd 0) (cdr narg-field))

        (am-lbl cgc continue-lbl)))))

(define bump-allocator-fudge-size 128)
(define check-heap? #t)
(define (am-default-allocate-memory load-mem-opnd-address)
  (lambda (cgc dest-reg bytes offset frame)
    (define (check-heap-limit)
      (if check-heap?
        (let* ((heap-limit (car (get-processor-state-field cgc 'heap-limit)))
              (temp1 (get-processor-state-field cgc 'temp1))
              (return-lbl1 (make-unique-label cgc "call-gc"))
              (return-lbl2 (make-unique-label cgc "return-from-gc"))
              (return-lbl3 (make-unique-label cgc "resume-execution")))
          ;; Reset bytes allocated count
          (codegen-context-memory-allocated-set! cgc 0)

          ;; Not "or equal", because we can't exceed the fudge
          (am-compare-jump cgc
            (mk-test (condition-greater #f #f) (get-heap-pointer cgc) heap-limit)
            return-lbl1 #f)

          (am-lbl cgc return-lbl3)

          ;; Add internal return point after unconditional jump
          (add-delayed-action cgc 'heap-limit-check delayed-local-never-execute
            (lambda ()
              ;; Jump to handler
              (am-lbl cgc return-lbl1)
              (am-mov cgc (car temp1) return-lbl2 (cdr temp1))
              (call-handler cgc 'handler_heap_limit frame return-lbl2)
              (am-jmp cgc return-lbl3))))))

    (let* ((bytes-allocated (+ (codegen-context-memory-allocated cgc) bytes))
           (hp (get-heap-pointer cgc)))

      (codegen-context-memory-allocated-set! cgc bytes-allocated)

      (load-mem-opnd-address cgc dest-reg hp offset)
      (am-add cgc hp hp (int-opnd bytes))

      (if (>= bytes-allocated bump-allocator-fudge-size)
        (check-heap-limit)
        ;; Add delayed action to make sure the heap limit is tested before an
        ;; unconditional jump.
        (add-delayed-action-unique cgc 'heap-limit-check delayed-local-always-execute
          (lambda ()
            (if (> (codegen-context-memory-allocated cgc) 0)
              (check-heap-limit))))))))

(define (am-default-place-extra-data cgc) #f) ; XXX

;;------------------------------------------------------------------------------
;;----------------------------------- Utils ------------------------------------
;;------------------------------------------------------------------------------

;;  Utils: Jumps and calls with return

;; Must set arguments before calling this function
(define (jump-with-return-point cgc location return-lbl frame internal?)
  (let* ((proc (codegen-context-current-proc cgc))
         (struct-position (codegen-context-label-struct-position cgc)))

    (am-jmp cgc location)

    ;; Return point
    (set-proc-label-index cgc proc return-lbl struct-position)
    (put-return-point-label cgc return-lbl frame internal?)))

(define (call-handler cgc sym frame return-loc)
  (let* ((handler-loc (car (get-processor-state-field cgc sym))))
    (jump-with-return-point cgc handler-loc return-loc frame #t)))

;;  Utils: Function call arguments

;; Count starts at 1
;; Todo: Optimize. This is not very efficient...
(define (get-nth-arg cgc start-fs total nth)
  (define (get-frames count)
    (map (lambda (i) (frame cgc start-fs i)) (iota count 1)))

  (define (get-registers count)
    (map (lambda (i) (get-register cgc i)) (iota count 1)))

  (let* ((target (codegen-context-target cgc))
         (narg-in-regs (target-nb-arg-regs target))
         (narg-in-frames (- total narg-in-regs))
         (frames (get-frames narg-in-frames))
         (regs (get-registers narg-in-regs))
         (arg-opnds (append frames regs)))
    (list-ref arg-opnds (- nth 1))))

(define (get-args-opnds cgc start-fs total)
  (map
    (lambda (n) (get-nth-arg cgc start-fs total n))
    (iota total 1)))

;; ***** Utils - Abstract machine definition helper

;; Get appropriate am-db, am-dw, am-dd, am-dq
(define (make-am-data am-db am-dw am-dd am-dq)
  (lambda (cgc width data)
    (let ((fun
            (case width
              ((8)  am-db)
              ((16) am-dw)
              ((32) am-dd)
              ((64) am-dq)
              (else (compiler-internal-error "am-data - Unknown width: " width)))))
      (if (list? data)
        (for-each (lambda (datum) (fun cgc datum)) data)
        (fun cgc data)))))

;;------------------------------------------------------------------------------
;;------------------------------ Delayed actions -------------------------------
;;------------------------------------------------------------------------------

;; Sometimes, we may want to place code in the program without it being in
;; the current execution path. For example, some error handlers are only
;; called in extraordinary circumstances and don't need to be spacially local
;; to the code it's called by. Ideally, we would want to place that error handler
;; out of any direct code path so we never have to skip over it, thus saving a
;; jump instruction and increasing instruction density. Another use is to add
;; data. Take for example ARM's move instruction. It can only load some
;; immediates -- the values that can't must be loaded from memory. Thus, we need
;; a way to make sure those immediates exist somewhere in memory.

;; Other times, we need to execute some code, but it can wait right before
;; exiting the current basic block. For example, heap overflow must be regularly
;; tested and the fudge often allows us to wait until the end of the basic block.
;; This is a necessary optimization as testing the heap after each allocation is
;; very expensive.

;; Delayed actions are a solution to those problems. They give us the option of
;; placing code in the future at point at different points of the code.
;; Depending on the situation, we may want:
;;    Code that gets executed at the end of basic block
;;      Useful for polling
;;    Code that is out of the current execution path, but spacially close.
;;      Useful for error handlers/internal return points used only by basic block.
;;    Code that's "somewhere"
;;      Useful when having code used by many different part of the code
;; We may add more in the future when necessary.

;; Under the hood, they're just thunks that get executed either:
;;  At the end of a basic block before the unconditional jump
;;  At the end of a basic block after the unconditional jump
;;  After the last basic block (Near the non-inlined primitives)

(define delayed-local-always-execute 'local-always)
(define delayed-local-never-execute  'local-never)
(define delayed-global               'global-never)

(define (delayed-action identifier condition thunk)
  (list identifier condition thunk))

(define delayed-action-identifier car)
(define delayed-action-condition  cadr)
(define delayed-action-thunk      caddr)

(define (add-delayed-action cgc identifier condition thunk)
  (let ((actions (codegen-context-delayed-actions cgc))
        (action (delayed-action identifier condition thunk)))
    (codegen-context-delayed-actions-set! cgc (cons action actions))))

(define (add-delayed-action-unique cgc identifier condition thunk)
  (let ((actions (codegen-context-delayed-actions cgc))
        (action (delayed-action #f condition thunk)))
    (if (not (delayed-action-exist? cgc identifier))
      (codegen-context-delayed-actions-set! cgc (cons action actions)))))

(define (remove-delayed-action cgc identifier)
  (let ((actions (codegen-context-delayed-actions cgc))
        (exist? (delayed-action-exist? cgc identifier)))
    (codegen-context-delayed-actions-set! cgc
      (filter
        (lambda (action) (equal? identifier (delayed-action-identifier action)))
        actions))
    exist?))

(define (delayed-action-exist? cgc identifier)
  (let ((actions (codegen-context-delayed-actions cgc)))
    (member identifier (map delayed-action-identifier actions))))

(define (get-delayed-actions cgc condition)
  (filter
    (lambda (action) (equal? condition (delayed-action-condition action)))
    (codegen-context-delayed-actions cgc)))

(define (get-other-delayed-actions cgc condition)
  (filter
    (lambda (action) (not (equal? condition (delayed-action-condition action))))
    (codegen-context-delayed-actions cgc)))

(define (execute-delayed-actions cgc condition)
  (let ((actions (reverse (get-delayed-actions cgc condition))))
    (codegen-context-delayed-actions-set! cgc
      (get-other-delayed-actions cgc condition))
    (for-each
      (lambda (action)
        ((delayed-action-thunk action)))
      actions)
    ;; Some delayed actions may have added more delayed actions.
    ;; Execute these actions immediately if their condition == condition
    (if (not (null? actions))
      (execute-delayed-actions cgc condition))))

;;------------------------------------------------------------------------------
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

(define (encode-jump-instr cgc prev-code code next-code)
  (define (make-jump-opnd opnd)
    (if (stk? opnd)
      (frame cgc (proc-jmp-frame-size code) (stk-num opnd))
      (make-opnd cgc opnd)))
  (let* ((gvm-instr (code-gvm-instr code))
         (proc (codegen-context-current-proc cgc))
         (jmp-opnd (jump-opnd gvm-instr))
         (jmp-loc (make-jump-opnd jmp-opnd))
         (label-num (label-lbl-num (bb-label-instr (code-bb code)))))

    ;; Pop stack if necessary
    (alloc-frame cgc (proc-frame-slots-gained code))

    (if (jump-poll? gvm-instr)
      (am-poll cgc (gvm-instr-frame gvm-instr)))

    ;; Save return address if necessary
    (if (jump-ret gvm-instr)
      (let* ((label-ret-num (jump-ret gvm-instr))
             (label-ret-opnd (get-proc-label cgc proc label-ret-num)))
        (am-mov cgc (get-register cgc 0) label-ret-opnd)))

    ;; Set arg count
    (if (jump-nb-args gvm-instr)
      (am-set-narg cgc (jump-nb-args gvm-instr)))

    ;; Set r4 if applicable
    (if (and (jump-nb-args gvm-instr)
             (equal? 'x86-32 (get-arch-name cgc))
             (not (lbl? jmp-opnd)))
      (am-mov cgc (get-self-register cgc) jmp-loc))

    (cond
      ;; Jump to next label?
      ((and
        (lbl? jmp-opnd)
        (= (lbl-num jmp-opnd) (+ 1 label-num))
        (equal? 'simple (get-next-label-type proc code)))
        ;; Jump to next label AND Next label is simple => No need to jump
        #f)

      (else
        (execute-delayed-actions cgc delayed-local-always-execute)
        ;; if x86: jmp-loc is already loaded in self-register
        (if (and (jump-nb-args gvm-instr)
                (equal? 'x86-32 (get-arch-name cgc))
                (not (lbl? jmp-opnd)))
          (am-jmp cgc (get-self-register cgc))
          (am-jmp cgc jmp-loc))
        (execute-delayed-actions cgc delayed-local-never-execute)))))


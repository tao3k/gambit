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

(define (encode-ifjump-instr cgc prev-code code next-code)
  (let* ((gvm-instr (code-gvm-instr code))
         (proc (codegen-context-current-proc cgc))
         (next-label-num (+ 1 (label-lbl-num (bb-label-instr (code-bb code)))))
         (true-label-num (ifjump-true gvm-instr))
         (false-label-num (ifjump-false gvm-instr))
         (true-label (get-proc-label cgc proc true-label-num))
         (false-label (get-proc-label cgc proc false-label-num))
         (next-label-type (get-next-label-type proc code))
         (simple? (equal? next-label-type 'simple))
         (true-loc  (if (and simple? (= next-label-num true-label-num))
            #f true-label))
         (false-loc (if (and simple? (= next-label-num false-label-num))
            #f false-label))
         (prim-sym (proc-obj-name (ifjump-test gvm-instr))))

    ;; Pop stack if necessary
    (alloc-frame cgc (proc-frame-slots-gained code))

    (execute-delayed-actions cgc delayed-local-always-execute)

    (if (apply-ifjump-optimization? cgc prev-code code)
      (let* ((inverse-jumps? (equal? "##not" prim-sym))
             (apply-instr (code-gvm-instr prev-code))
             (apply-loc (make-opnd cgc (apply-loc apply-instr)))
             (apply-prim-name (proc-obj-name (apply-prim apply-instr)))
             (apply-prim-obj (get-primitive-object cgc apply-prim-name))
             (opnds (apply-opnds apply-instr))
             (args (map (lambda (opnd) (make-opnd cgc opnd)) opnds)))
        ((get-primitive-function apply-prim-obj) cgc
          (then-jump
            (if inverse-jumps? false-loc true-loc)
            (if inverse-jumps? true-loc false-loc)
            apply-loc)
          args))

      (let* ((prim-obj (get-primitive-object cgc prim-sym))
             (prim-fun (get-primitive-function prim-obj))
             (opnds (ifjump-opnds gvm-instr))
             (args (map (lambda (opnd) (make-opnd cgc opnd)) opnds)))
        (if (not prim-obj)
          (compiler-internal-error "encode-ifjump-instr - Primitive not implemented: " prim-sym))
        (prim-fun cgc (then-jump true-loc false-loc) args)))

      (if (and true-loc false-loc)
        (execute-delayed-actions cgc delayed-local-never-execute))))

;; ***** Apply instruction encoding

(define (encode-apply-instr cgc prev-code code next-code)
  (let* ((gvm-instr (code-gvm-instr code))
         (prim-sym (proc-obj-name (apply-prim gvm-instr)))
         (prim-obj (get-primitive-object cgc prim-sym))
         (prim-fun (get-primitive-function prim-obj))
         (loc (apply-loc gvm-instr))
         (then (if loc (then-move (make-opnd cgc loc)) then-nothing))
         (args (map (lambda (opnd) (make-opnd cgc opnd)) (apply-opnds gvm-instr))))
    (if (not (apply-ifjump-optimization? cgc code next-code))
      (prim-fun cgc then args))))

;; Checks for the pattern:
;;    loc = (prim ...)         <- gvm-instr1
;;    if loc ...               <- gvm-instr2
(define (apply-ifjump-optimization? cgc code1 code2)
  (if (and code1 code2)
      (let ((gvm-instr1 (code-gvm-instr code1))
            (gvm-instr2 (code-gvm-instr code2)))
        (and (eq? (gvm-instr-type gvm-instr1) 'apply)
             (eq? (gvm-instr-type gvm-instr2) 'ifjump)
             (let* ((prim-sym (proc-obj-name (apply-prim gvm-instr1)))
                    (prim-obj (get-primitive-object cgc prim-sym)))
               (and prim-obj (get-primitive-jump-inlinable? prim-obj)))
             (let ((opnds (ifjump-opnds gvm-instr2)))
               (and (pair? opnds)
                    (null? (cdr opnds))
                    (eqv? (apply-loc gvm-instr1)
                          (car opnds))))))
      #f))

;; ***** Copy instruction encoding

(define (encode-copy-instr cgc prev-code code next-code)
  (define empty-frame-val #f); (int-opnd 0))
  (let* ((gvm-instr (code-gvm-instr code))
         (src (copy-opnd gvm-instr))
         (dst (copy-loc gvm-instr))
         (src-opnd (if src (make-opnd cgc src) empty-frame-val))
         (dst-opnd (make-opnd cgc dst)))
    (if src-opnd
      (am-mov cgc dst-opnd src-opnd (get-word-width-bits cgc)))))

;; ***** Close instruction encoding

(define (encode-close-instr cgc prev-code code next-code)
  (define proc (codegen-context-current-proc cgc))
  (define gvm-instr (code-gvm-instr code))
  (define frame (gvm-instr-frame gvm-instr))
  (define offset (header-offset 'subtyped (get-word-width cgc)))
  (define width (get-word-width cgc))
  (define width-bits (get-word-width-bits cgc))

  ;; Todo: Update for x86-32 and ARM
  (define executable-code
    (case (get-arch-name cgc)
      ((x86-32)
        (list (asm-signed-lo (* 256 #xfb66ff) 32))) ;; Encoded jmp [esi-5]
      ((x86-64)
        (list (* 256 #xfffffff115ff))) ;; Encoded call [rip-15]
      ((arm)
        (compiler-internal-error "TODO: ARM not implemented"))
      (else
        (compiler-error "encode-close-instr, unknown arch"))))
  (define code-length (length executable-code))

  (define clo-ref-fields '())

  (define (mk-opnd opnd) (make-opnd cgc opnd))

  ;; Index 0 is header
  (define (mov-at-clo-index index reg opnd)
    (am-mov cgc
      (mem-opnd reg (+ (* width index) offset))
      opnd width-bits))

  (define (allocate-closure clo unitialized-locs)
    (let* ((loc (mk-opnd (closure-parms-loc clo)))
           (clo-lbl (get-proc-label cgc proc (closure-parms-lbl clo)))
           (clo-opnds (map mk-opnd (closure-parms-opnds clo)))
           (size (* (get-word-width cgc) (+ 2 code-length (length clo-opnds)))))

      (mov-into cgc loc '(reg) clo-opnds
        (lambda (reg)
          (am-allocate-memory cgc reg size (- offset) frame)

          ;; Place header
          (mov-at-clo-index 0 reg
            (int-opnd (+
                        (arithmetic-shift 14 head-type-tag-bits)
                        (* 256 (- size width)))))
          ;; Place entry
          (mov-at-clo-index 1 reg clo-lbl)
          ;; Place code
          (for-each
            (lambda (code i) (mov-at-clo-index (+ 1 i) reg (int-opnd code)))
            executable-code
            (iota code-length 1))
          ;; Place value of free variables if not a clo-loc of another closure
          (let loop ((opnds clo-opnds) (n (+ 1 code-length 1)))
            (if (not (null? opnds))
              (let ((opnd (car opnds)))
                (cond
                  ((member opnd unitialized-locs)
                    (set! clo-ref-fields
                      (cons (list loc n opnd) clo-ref-fields)))
                  ((equal? opnd loc)
                    (mov-at-clo-index n reg reg))
                  (else
                    (mov-at-clo-index n reg opnd)))
                (loop (cdr opnds) (+ n 1)))))))))

  (let loop ((closures (close-parms gvm-instr))
             (closure-locs
                (map
                  (lambda (clo) (mk-opnd (closure-parms-loc clo)))
                  (close-parms gvm-instr))))
    (if (not (null? closures))
      (begin
        (allocate-closure (car closures) (cdr closure-locs))
        (loop (cdr closures) (cdr closure-locs)))))

  ;; Set unitialized fields
  ;; Todo: Optimize case where clo-ref-fields contains multiple elements with the same loc
  (for-each
    (lambda (info)
      (let ((loc (car info))
            (index (cadr info))
            (opnd (caddr info)))
        (load-if-necessary cgc '(reg) loc
          (lambda (reg) (mov-at-clo-index index reg opnd)))))
    clo-ref-fields))

;; ***** Switch instruction encoding

(define (encode-switch-instr cgc prev-code code next-code)
  (compiler-internal-error
    "encode-switch-instr: switch instruction not implemented"))

;; ***** GVM helper methods

(define (get-code-list proc)
  (let ((bbs (proc-obj-code proc)))
    (if (bbs? bbs)
      (bbs->code-list bbs)
      #f)))

(define (get-bb proc index)
  (let ((bbs (proc-obj-code proc)))
    (if (bbs? bbs)
      (if (< index (stretchable-vector-length (bbs-basic-blocks bbs)))
      (lbl-num->bb index bbs)
        #f)
      #f)))

;; First label always start with 1
(define (get-parent-proc-label cgc proc)
  (get-proc-label cgc proc 1))

(define (proc-lbl-frame-size code)
  (bb-entry-frame-size (code-bb code)))

(define (proc-jmp-frame-size code)
  (bb-exit-frame-size (code-bb code)))

(define (proc-frame-slots-gained code)
  (bb-slots-gained (code-bb code)))

(define (label-instr-label cgc proc label-num)
  (get-proc-label cgc proc label-num))

;;------------------------------------------------------------------------------
;;------------------------------ Lowlevel Bridge -------------------------------
;;------------------------------------------------------------------------------

;; Processor state table


;; The ps register names the carrier. Scalar call/allocation guards stay here;
;; Scheme roots are loaded/stored by the C bridge through its context pointer.

(define USE_BRIDGE #t)

;; Todo: Support gvm-reg other than 0|1|2|3|4
(define (get-processor-state-field cgc sym)
  (define word-width (get-word-width cgc))

  (define (fields-lowlevelexec) `(
    (entry-pc                ,word-width)
    (saved-r1                ,word-width)
    (return-stack-pointer    ,word-width)
    (return-handler          ,word-width)
    ))

  (define (fields-regular) `(
    (stack-trip              ,word-width)
    (context                 ,word-width)
    (heap-limit              ,word-width)
    (nargs                   ,word-width)
    (handler_sfun_conv_error ,word-width)
    (handler_cfun_conv_error ,word-width)
    (handler_stack_limit     ,word-width)
    (handler_heap_limit      ,word-width)
    (handler_not_proc        ,word-width)
    (handler_not_proc_glo    ,word-width)
    (handler_wrong_nargs     ,word-width)
    (handler_get_rest        ,word-width)
    (handler_get_key         ,word-width)
    (handler_get_key_rest    ,word-width)
    (handler_force           ,word-width)
    (handler_return_to_c     ,word-width)
    (handler_break           ,word-width)
    (internal_return         ,word-width)
    (dynamic_env_bind_return ,word-width)
    (temp1                   ,word-width)
    (temp2                   ,word-width)
    (temp3                   ,word-width)
    (temp4                   ,word-width)
    ))

  ;; The word-coordinate contract is checked against C offsetof values.
  ;; This prefix is independent of carrier interrupts, TLS and collector state.

  ;; Returns a pair of the offset from start of lst and the width of the field
  (define (find-field lst accum)
    (if (null? lst)
      -1 ;; Error value
      (let* ((field (car lst))
             (field-sym (car field))
             (width (cadr field)))
        (if (equal? sym field-sym)
          (cons accum (* 8 width))
          (find-field (cdr lst) (+ width accum))))))

  (let* ((fields
          (if USE_BRIDGE
            (append (fields-lowlevelexec) (fields-regular))
            (fields-regular)))
         (target-offset
          (case (get-arch-name cgc)
            ((RV32I arm) -4)
            ((RV64I) -8)
            (else 0)))
         (offset
          (if USE_BRIDGE
            (apply + (map cadr (fields-lowlevelexec)))
            0))
         (field (find-field fields 0)))

  (if (eq? -1 field)
    (compiler-internal-error "Unknown processor state field: " sym))

    ;; Cons of mem-opnd and width
    (cons
      (mem-opnd (get-pstate-pointer cgc) (- (car field) offset target-offset))
      (cdr field))))

;; Pure projection for the C bridge contract, not a new instruction operand.
;; offsetof assertions in the existing frame fixture validate this prefix.
(define (get-execution-context-field cgc sym)
  (let ((word-width (get-word-width cgc)))
  (define (fields-context) `(
    (stack-limit             ,word-width)
    (frame-pointer           ,word-width)
    (stack-start             ,word-width)
    (stack-break             ,word-width)
    (heap-pointer            ,word-width)
    (gvm-reg0                ,word-width)
    (gvm-reg1                ,word-width)
    (gvm-reg2                ,word-width)
    (gvm-reg3                ,word-width)
    (gvm-reg4                ,word-width)
    (program-counter         ,word-width)
    (saved-obj0              ,word-width)
    (saved-obj1              ,word-width)
    (saved-obj2              ,word-width)
    (type-cache0             ,word-width)
    (type-cache1             ,word-width)
    ))

    (let loop ((fields (fields-context)) (offset 0))
      (cond ((null? fields)
             (compiler-internal-error "Unknown execution context field: " sym))
            ((eq? sym (caar fields)) (cons offset (* 8 (cadar fields))))
            (else (loop (cdr fields) (+ offset (cadar fields))))))))

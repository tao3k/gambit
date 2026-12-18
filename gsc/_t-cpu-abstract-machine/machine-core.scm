;;------------------------------------------------------------------------------
;;-----------------------  Abstract Machine definition  ------------------------
;;------------------------------------------------------------------------------
;;
;;  We define an abstract instruction set which we program against for most of
;;  the backend. Most of the code is moving data between registers and the stack
;;  and jumping to locations, so it allows the reuse of most of the code between
;;  native backends (x86, x64, ARM, RISC-V, etc.).
;;
;;
;;  The following non-branching instructions are required:
;;    am-lbl cgc label #!optional alignment
;;      Place label.
;;      alignment: (Multiple, Offset)
;;
;;    am-mov cgc destination source
;;      Move value in source into destination.
;;      It is used both as load and store on load/store architectures.
;;      destination: reg/mem/label
;;      source: reg/mem/imm/label
;;      TODO: Global
;;
;;    am-add cgc destination operand1 operand2
;;      Add operand1 and operand2, puts the result in destination.
;;      destination = operand1 + operand2
;;    am-sub cgc destination operand1 operand2
;;      Subtracts operand2 from operand2, puts the result in destination.
;;      destination = operand1 - operand2
;;    am-mul cgc destination operand1 operand2
;;      Multiplies operand1 and operand2, puts the result in destination.
;;      destination = operand1 * operand2
;;    am-div cgc destination operand1 operand2
;;      Divides operand1 by operand2, puts the result in destination.
;;      destination = operand1 / operand2
;;
;;  The following branching instructions are required:
;;    am-jmp cgc destination
;;      Jump to location.
;;      destination: reg/mem/label
;;    am-compare-jump cgc test destination-if-true destination-if-false
;;      Jump to location only if condition is set after comparison.
;;      test: (condition, operand1, operand2)
;;    am-compare-move cgc test destination source-true source-false
;;      Move value choosen by the test into destination.
;;      destination:  reg/mem/label
;;      source-true:  reg/mem/imm/label
;;      source-false: reg/mem/imm/label
;;
;;      data Condition = Equal
;;                     | NotEqual
;;                     | Greater Equal Signed
;;                     | NotGreater Equal Signed
;;
;;      type Equal  = Bool
;;      type Signed = Bool
;;
;;  The following no-op instruction have to be defined
;;    am-data cgc width value
;;      Place at current location the value with given width.
;;      width: '8 | '16 | '32 | '64
;;
;;  To add new backend, see x64 backend as example.

;; Backend object: Has all the information to encode the GVM instructions.
(define (make-backend make-cgc-fun info instructions routines)
  (vector
    make-cgc-fun
    info
    instructions
    routines))

(define info-index 1)
(define instructions-index 2)
(define routines-index 3)

;;  Fields:
;;    word-width : Machine word length in bytes
;;    endianness : 'le or 'be
;;    load-store : See note 3
;;    self-register: r4 gvm register
;;    frame-pointer-reg: Register pointing to current frame
;;    frame-offset: Offset to frame
;;    clo-trampoline-size: Closure trampoline size
;;
;;    primitive-table : Table between symbol and primitive object
;;      For symbols: see _prims.scm
;;      data Primitive = (function: cgc -> operands -> ())
;;                       (arity: int)
;;                       (inlinable: bool)
;;                       (testable: bool)
;;
;;    main-registers  : (Vector) Registers that map directly to GVM registers
;;    extra-registers : (Vector) Extra registers that can be overwritten at any time.
;;      Note: #extra-registers must >= 3.
(define (cpu-make-info
          arch-name word-width endianness load-store
          frame-offset clo-trampoline-size primitive-table
          gvm-reg-count gvm-arg-reg-count registers
          pstate-pointer frame-pointer heap-pointer)
  (vector
    arch-name word-width endianness load-store
    frame-offset clo-trampoline-size primitive-table
    gvm-reg-count gvm-arg-reg-count registers
    pstate-pointer frame-pointer heap-pointer))

(define (make-instruction-dictionnary
          am-lbl am-data
          am-mov
          am-add am-sub am-mul am-div
          am-jmp am-compare-jump
          am-compare-move)
  (vector
    am-lbl am-data
    am-mov
    am-add am-sub am-mul am-div
    am-jmp
    am-compare-jump am-compare-move))

(define (make-routine-dictionnary
          poll
          set-narg
          check-narg
          allocate-memory
          place-extra-data)
  (vector poll set-narg check-narg allocate-memory place-extra-data))

(define (get-in-target target i1 i2)
  (let* ((info (target-extra target 0))
         (field (vector-ref (vector-ref info i1) i2)))
    field))

(define (get-in-cgc cgc i1 i2)
  (let* ((target (codegen-context-target cgc))
         (info (target-extra target 0))
         (field (vector-ref (vector-ref info i1) i2)))
    field))

(define (exec-in-cgc cgc i1 i2 args)
  (apply (get-in-cgc cgc i1 i2) args))

;; ***** AM: Info fields

;; NOTICE THAT IT TAKES A TARGET INSTEAD OF CGC
(define (get-make-cgc-fun target)
  (let* ((info (target-extra target 0))
         (field (vector-ref info 0)))
    field))

(define (get-arch-name cgc)           (get-in-cgc cgc info-index 0))
(define (get-word-width cgc)          (get-in-cgc cgc info-index 1))
(define (get-word-width-bits cgc)     (* 8 (get-word-width cgc)))
(define (get-endianness cgc)          (get-in-cgc cgc info-index 2))
(define (is-load-store? cgc)          (get-in-cgc cgc info-index 3))
(define (get-frame-offset cgc)        (get-in-cgc cgc info-index 4))
(define (get-clo-trampoline-size cgc) (get-in-cgc cgc info-index 5))
(define (get-primitives cgc)          (get-in-cgc cgc info-index 6))
(define (get-gvm-reg-count cgc)       (get-in-cgc cgc info-index 7))
(define (get-gvm-arg-reg-count cgc)   (get-in-cgc cgc info-index 8))
(define (get-registers  cgc)          (get-in-cgc cgc info-index 9))
(define (get-pstate-pointer cgc)      (get-in-cgc cgc info-index 10))
(define (get-frame-pointer cgc)       (get-in-cgc cgc info-index 11))
(define (get-heap-pointer cgc)        (get-in-cgc cgc info-index 12))

(define (get-primitive-table targ)
  (get-in-target targ info-index 6))

(define (get-primitive-object cgc name)
  (let* ((table (get-primitives cgc)))
    (table-ref table (string->symbol name) #f)))

;; ***** AM: Instructions fields

(define (apply-instruction cgc index args)
  (exec-in-cgc cgc instructions-index index (cons cgc args)))

(define (am-lbl cgc . args)              (apply-instruction cgc 0 args))
(define (am-data cgc . args)             (apply-instruction cgc 1 args))
(define (am-mov cgc . args)              (apply-instruction cgc 2 args))
(define (am-add cgc . args)              (apply-instruction cgc 3 args))
(define (am-sub cgc . args)              (apply-instruction cgc 4 args))
(define (am-mul cgc . args)              (apply-instruction cgc 5 args))
(define (am-div cgc . args)              (apply-instruction cgc 6 args))
(define (am-jmp cgc . args)              (apply-instruction cgc 7 args))
(define (am-compare-jump cgc . args)     (apply-instruction cgc 8 args))
(define (am-compare-move cgc . args)     (apply-instruction cgc 9 args))

;; ***** AM: Routines fields

(define (apply-routine cgc index args)
  (exec-in-cgc cgc routines-index index (cons cgc args)))

(define (am-poll cgc . args)               (apply-routine cgc 0 args))
(define (am-set-narg cgc . args)           (apply-routine cgc 1 args))
(define (am-check-nargs cgc . args)        (apply-routine cgc 2 args))
(define (am-allocate-memory cgc . args)    (apply-routine cgc 3 args))
(define (am-place-extra-data cgc . args)   (apply-routine cgc 4 args))

;;------------------------------------------------------------------------------
;;-----------------------------  Label functions  ------------------------------
;;------------------------------------------------------------------------------

(define (table-get-or-set table key def-val)
  (let ((x (table-ref table key #f)))
    (if x
      x
      (begin
        (table-set! table key def-val)
        def-val))))

;; If identifier is a number, will return the bb at index of the proc passed as argument
(define (get-proc-label cgc proc identifier)
  (define (make-label-id proc-name)
    (cond
      ((number? identifier)
        (string->symbol (string-append
          "_proc_"
          proc-name
          "_"
          (number->string identifier))))
      (else
        identifier)))

  (let* ((proc-name (proc-obj-name proc))
         (label-id (make-label-id proc-name))
         (label (lbl-opnd (asm-make-label cgc label-id)))
         (primitive-table (codegen-context-primitive-labels-table cgc))
         (procs-labels-table (codegen-context-proc-labels-table cgc))
         (proc-labels-table ;; Table of (label, label-id, index)
            (table-get-or-set
              procs-labels-table
              proc-name
              (make-table 'test: equal?))))

    ;; Add label to primitive table only if entry point
    (if (eq? 1 identifier)
      (car (table-get-or-set primitive-table label-id (cons label proc))))

    (car (table-get-or-set proc-labels-table label-id (cons label -1)))))

(define (set-proc-label-index cgc proc label index)
  (let* ((proc-name (proc-obj-name proc))
         (lbl-id (asm-label-name (lbl-opnd-label label)))
         (procs-labels-table (codegen-context-proc-labels-table cgc))
         (proc-labels-table ;; Table of (label, label-id, index)
           (table-get-or-set
             procs-labels-table
             proc-name
             (make-table 'test: equal?))))
    (let ((ref (table-get-or-set proc-labels-table lbl-id (cons label index))))
      (set-cdr! ref index))))

(define (get-label cgc sym)
  (let* ((table (codegen-context-other-labels-table cgc))
         (def-lbl (lbl-opnd (asm-make-label cgc sym))))
    (table-get-or-set table sym def-lbl)))

;; Useful for branching
(define (make-unique-label cgc prefix #!optional (add-suffix #t))
  (define (lbl->id num)
    (string->symbol (string-append
      (if prefix prefix "other")
      (if add-suffix (number->string num) ""))))

  (let* ((id (get-unique-id))
         (label-id (lbl->id id)))
    (lbl-opnd (asm-make-label cgc label-id))))

;; Return unique id
(define unique-id 0)
(define (get-unique-id)
  (set! unique-id (+ unique-id 1))
  unique-id)

;;------------------------------------------------------------------------------
;;------------------------- Abstract machine operands --------------------------
;;------------------------------------------------------------------------------

(define (tagged-object? tag pair) (and (pair? pair) (equal? tag (car pair))))

;; Registers are fixnums

(define reg-opnd? fixnum?)

(define (int-opnd n)               (list 'int-opnd n))
(define (int-opnd? pair)           (tagged-object? 'int-opnd pair))
(define (int-opnd-value pair)      (cadr pair))
(define (int-opnd-negative pair)   (int-opnd (- (int-opnd-value pair))))

(define (obj-opnd obj)             (list 'obj-opnd obj))
(define (obj-opnd? pair)           (tagged-object? 'obj-opnd pair))
(define (obj-opnd-value pair)      (cadr pair))

;; reg-offset and scale aren't supported by the abstract machine
;; Backends can use these fields to extend the abstract machine instructions.
(define (mem-opnd register offset #!optional (reg-offset #f) (scale 0))
  (list 'mem-opnd register offset reg-offset scale))
(define (mem-opnd? pair)           (tagged-object? 'mem-opnd pair))
(define (mem-opnd-base pair)       (list-ref pair 1))
(define (mem-opnd-offset pair)     (list-ref pair 2))
(define (mem-opnd-reg-offset pair) (list-ref pair 3))
(define (mem-opnd-scale pair)      (list-ref pair 4))

(define (lbl-opnd label #!optional (offset 0)) (list 'lbl-opnd label offset))
(define (lbl-opnd? pair)           (tagged-object? 'lbl-opnd pair))
(define (lbl-opnd-label pair)      (cadr pair))
(define (lbl-opnd-offset pair)     (caddr pair))

(define (glo-opnd name)            (list 'glo-opnd name))
(define (glo-opnd? pair)           (tagged-object? 'glo-opnd pair))
(define (glo-opnd-name pair)       (cadr pair))

(define (opnd-with-offset opnd offset)
  (cond
    ((reg-opnd? opnd) (mem-opnd opnd offset))
    ((mem-opnd? opnd) (mem-opnd (mem-opnd-base opnd) (+ offset (mem-opnd-offset opnd))))
    ((lbl-opnd? opnd) (lbl-opnd (lbl-opnd-label opnd) (+ offset (lbl-opnd-offset opnd))))
    (else (compiler-internal-error "opnd-with-offset - Incompatible operand: " opnd))))

(define (make-opnd cgc opnd)
  (define proc (codegen-context-current-proc cgc))
  (define code (codegen-context-current-code cgc))
  (define (make-obj val)
    (cond
      ((proc-obj? val)
        (get-parent-proc-label cgc val))
      ((imm-object? val)
        (int-opnd (imm-encode val)))
      ((ref-object? val)
        (obj-opnd val))
      (else
        (compiler-internal-error "make-opnd: Unknown object: " val))))

  (cond
    ((reg? opnd)
      (get-register cgc (reg-num opnd)))
    ((stk? opnd)
      (frame cgc (proc-lbl-frame-size code) (stk-num opnd)))
    ((lbl? opnd)
      (get-proc-label cgc proc (lbl-num opnd)))
    ((clo? opnd)
      (let ((r4 (get-self-register cgc))
            (offset (- (* (get-word-width cgc) (clo-index opnd)) 1)))
        (mem-opnd r4 offset)))
    ((glo? opnd)
      (glo-opnd (glo-name opnd)))
    ((obj? opnd)
      (make-obj (obj-val opnd)))
    (else
      (compiler-internal-error "make-opnd: Unknown GVM opnd: " opnd))))

(define (make-obj-opnd val)
  (cond
    ((imm-object? val)
      (int-opnd (imm-encode val)))
    ((ref-object? val)
      (obj-opnd val))
    (else
      (compiler-internal-error "make-obj-opnd: Unknown object: " val))))

(define any-opnd '(reg int mem lbl ind))
(define any-opnds '((reg int mem lbl ind)))
(define (opnd-type opnd)
  (cond
    ((reg-opnd? opnd) 'reg)
    ((int-opnd? opnd) 'int)
    ((mem-opnd? opnd) 'mem)
    ((lbl-opnd? opnd) 'lbl)
    ((obj-opnd? opnd) 'lbl)
    ((glo-opnd? opnd) 'ind)
    (else
      (compiler-internal-error "opnd-type - Unknown opnd: " opnd))))

(define (frame cgc fs n)
  (mem-opnd
    (get-frame-pointer cgc)
    (* (+ fs (- n) (get-frame-offset cgc))
       (get-word-width cgc))))

(define (alloc-frame cgc n)
  (if (not (= 0 n))
    (am-add cgc
      (get-frame-pointer cgc)
      (get-frame-pointer cgc)
      (int-opnd (- (* n (get-word-width cgc)))))))

;;------------------------------------------------------------------------------
;;------------------------------ Tests/Conditions ------------------------------
;;------------------------------------------------------------------------------

(define (mk-test operator operand1 operand2) (list operator operand1 operand2))
(define (test-condition test) (car test))
(define (test-operand1 test) (cadr test))
(define (test-operand2 test) (caddr test))

(define condition-equal (list 'equal))
(define condition-not-equal (list 'not-equal))

(define (condition-greater and-equal? signed) (list 'greater and-equal? signed))
(define (condition-lesser and-equal? signed) (list 'lesser and-equal? signed))

(define (get-condition cond) (car cond))

(define (cond-is-equal cond)
  (case (car cond)
    ((equal) #t)
    ((not-equal) #f)
    ((greater) (cadr cond))
    ((lesser) (cadr cond))))

(define (cond-is-signed cond)
  (case (car cond)
    ((equal) #t)
    ((not-equal) #t)
    ((greater) (caddr cond))
    ((lesser) (caddr cond))))

(define (invert-condition cond)
  (case (car cond)
    ((equal)
      condition-not-equal)
    ((not-equal)
      condition-equal)
    ((greater)
      (condition-lesser (not (cond-is-equal cond)) (cond-is-signed cond)))
    ((lesser)
      (condition-greater (not (cond-is-equal cond)) (cond-is-signed cond)))))

;;------------------------------------------------------------------------------
;;----------------------------- Register Selection -----------------------------
;;------------------------------------------------------------------------------

(define (get-register cgc n)
  (vector-ref (get-registers cgc) n))

(define (get-self-register cgc)
  (get-register cgc (- (get-gvm-reg-count cgc) 1)))

(define (get-register-index cgc reg)
  (let ((registers (get-registers cgc)))
    (let loop ((i 0))
      (if (< i (vector-length registers))
        (if (equal? reg (vector-ref registers i))
          i
          (loop (+ i 1)))
      -1))))

(define (get-free-register cgc needed-opnds action)
  (get-multiple-free-registers cgc 1 needed-opnds action))

(define (load-if-necessary cgc allowed-opnds opnd fun)
  (if (if (procedure? allowed-opnds)
          (allowed-opnds opnd)
          (member (opnd-type opnd) allowed-opnds))
    (fun opnd)
    (get-free-register cgc (list opnd)
      (lambda (reg)
        (am-mov cgc reg opnd)
        (fun reg)))))

(define (load-multiple-if-necessary cgc allowed-opnds-lst opnds fun)
  (let loop ((opnds opnds) (allowed-opnds-lst allowed-opnds-lst) (safe-opnds '()))
    (if (null? opnds)
      (apply fun (reverse safe-opnds))
      (load-if-necessary cgc (car allowed-opnds-lst) (car opnds)
        (lambda (safe-opnd)
          (loop
            (cdr opnds)
            (if (null? (cdr allowed-opnds-lst)) allowed-opnds-lst (cdr allowed-opnds-lst))
            (cons safe-opnd safe-opnds)))))))

(define (mov-into cgc opnd allowed-opnds needed-opnds fun)
  (if (member (opnd-type opnd) allowed-opnds)
    (fun opnd)
    (get-free-register cgc needed-opnds
      (lambda (reg)
        (fun reg)
        (am-mov cgc opnd reg)))))

; (define (mov-in-reg cgc opnd fun)
;   (get-free-register cgc
;     (lambda (reg)
;       (am-mov cgc reg opnd)
;       (fun reg)
;       (filled-register opnd))))

;; data Value = Dead | Filled Opnd Time | Live | LiveSaved Opnd
;; data Opnd  = Register Int | Stack Int | Closure Int | Global Symbol

(define dead-register 'dead)
(define (dead-register? sym) (equal? 'dead sym))

(define live-register 'live)
(define (live-register? sym) (equal? 'live sym))

(define (filled-register opnd #!optional (time -1)) (list 'filled opnd time))
(define (filled-register? pair) (and (pair? pair) (equal? 'filled (car pair))))
(define (filled-register-opnd pair) (cadr pair))
(define (filled-register-time pair) (caddr pair))

(define (live-saved-register opnd) (cons 'live-saved opnd))
(define (live-saved-register? pair) (and (pair? pair) (equal? 'live-saved (car pair))))
(define (live-saved-register-opnd pair) (cdr pair))

(define (reset-registers-status cgc)
  (let* ((registers (get-registers cgc))
         (size (vector-length registers))
         (alloc-vector (make-vector size dead-register)))
    ;; All registers are now available
    (codegen-context-registers-status-set! cgc alloc-vector)))

;; Return time id
(define selection-id 0)
(define (get-time-id)
  (set! selection-id (+ selection-id 1))
  selection-id)

(define (update-registers-status-from-frame cgc frame old-frame)
  (define registers-status (codegen-context-registers-status cgc))

  (define live-vars (frame-live frame))
  (define (live? var)
    (and var
      (or (varset-member? var live-vars)
          (and (eq? var closure-env-var)
               (varset-intersects?
                  live-vars
                  (list->varset (frame-closed frame)))))))

  (let loop ((reg-index 0)
             (regs (frame-regs frame))
             (regs-old (if old-frame (frame-regs old-frame) '())))

    (if (or (pair? regs) (pair? regs-old))
      (begin
        (cond
          ;; The status doesn't change
          ((eq? (live? (safe-car regs)) (live? (safe-car regs-old))) #f)
          ;; old reg is not in old-frame.
          ;; The register is now live.
          ((and (live? (safe-car regs)) (not (live? (safe-car regs-old))))
            (vector-set! registers-status reg-index live-register))
          ;; reg is not in frame.
          ;; We update the status of the register so it's empty/free
          ((and (not (live? (safe-car regs))) (live? (safe-car regs-old)))
            (vector-set! registers-status reg-index dead-register)))

        (loop (+ 1 reg-index) (safe-cdr regs) (safe-cdr regs-old))))))

(define (get-multiple-free-registers cgc count needed-opnds use)
  (define registers '())
  (define (accumulate-extra-register count)
    (choose-register cgc
      (lambda (reg)
        (if (>= count 1)
          (begin
            (set! registers (cons reg registers))
            (accumulate-extra-register (- count 1)))
          (begin
            (apply use registers))))
      (get-registers cgc)
      needed-opnds))

  (accumulate-extra-register count))

(define (choose-register cgc use registers reserved-opnds)
  (define registers-status (codegen-context-registers-status cgc))
  (define registers-status-list (vector->list registers-status))
  (define registers-list (vector->list registers))

  (define (use-register info)
    (let* ((reg (car info))
           (status (cadr info))
           (index (caddr info))
           (save? (live-register? reg))
           (save-loc (find-save-loc)))
      (if save?
        (am-mov cgc save-loc reg))

      (vector-set! registers-status index
        (if save? (live-saved-register save-loc) live-register))
      (let* ((new-status (use reg))
             (new-status*
              (if (equal? (void) new-status) dead-register new-status)))
        (if (and
              (not save?)
              (or
                (dead-register? new-status*)
                (live-register? new-status*)
                (live-saved-register? new-status*)
                (filled-register? new-status*)))
          (vector-set! registers-status index new-status*)))

      (if save?
        (am-mov cgc reg save-loc))))

  (define (find-save-loc)
    (let* ((current-frame (codegen-context-frame cgc))
           (frame-size (frame-size current-frame)))
      (let loop ((i 2))
        (if (not (member (frame cgc frame-size (+ frame-size 1 i)) reserved-opnds))
          (frame cgc frame-size (+ frame-size 1 i))
          (loop (+ i 1))))))

  (define (sort-fun info1 info2)
    (define (status-priority status)
      (cond
        ((dead-register? status) -1000)
        ((filled-register? status) (filled-register-time status))
        (else (compiler-internal-error "Invalid priority"))))

    (let* ((reg1 (car info1))
           (reg2 (car info2))
           (status1 (cadr info1))
           (status2 (cadr info2))
           (index1 (caddr info1))
           (index2 (caddr info2)))
      (if (= (status-priority status1) (status-priority status2))
        (> index1 index2) ;; Extra registers before GVM registers
        (< (status-priority status1) (status-priority status2)))))

  (define (filter-available-reg info)
    (and
      (not (member (car info) reserved-opnds))
      (not (live-register? (cadr info)))
      (not (live-saved-register? (cadr info)))))

  (define (filter-live-reg info)
    (and (not (member (car info) reserved-opnds)) (live-register? (cadr info))))

  (let* ((lst
          (map list
            registers-list
            registers-status-list
            (iota (length registers-list))))
         (live-registers (filter filter-live-reg lst))
         (filtered (filter filter-available-reg lst))
         (sorted (sort-list filtered sort-fun)))
    (if (not (null? sorted))
      (use-register (car sorted))
      (if (not (null? live-registers))
        (use-register (car live-registers))
        (compiler-internal-error "choose-register - No free or saveable live registers to use")))))


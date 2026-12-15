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


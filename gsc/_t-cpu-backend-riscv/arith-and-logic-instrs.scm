(define (riscv-add-instr cgc dest opnd1 opnd2)
  (riscv-arith-instr riscv-add cgc dest opnd1 opnd2))

(define (riscv-sub-instr cgc dest opnd1 opnd2)
  (riscv-arith-instr riscv-sub cgc dest opnd1
                     (if (int-opnd? opnd2)
                         (int-opnd-negative opnd2)
                         opnd2)))

(define (riscv-mul-instr cgc dest opnd1 opnd2)
  (compiler-internal-error "TODO riscv-mul-instr + encoding of M extension"))

(define (riscv-div-instr cgc dest opnd1 opnd2)
  (compiler-internal-error "TODO riscv-div-instr + encoding of M extension"))

(define (riscv-jmp-instr cgc opnd)
  (if (lbl-opnd? opnd)
      (riscv-j cgc (make-riscv-opnd opnd))
      (load-if-necessary cgc '(reg int lbl) opnd
        (lambda (opnd)
          (if (reg-opnd? opnd)
              (riscv-jr cgc (make-riscv-opnd opnd))
              (riscv-j cgc (make-riscv-opnd opnd)))))))

(define (riscv-branch-instrs condition)
  (case (get-condition condition)
    ((equal)
     (cons riscv-beq riscv-bne))
    ((greater)
     (cond
       ((and (cond-is-equal condition) (cond-is-signed condition))
        (cons riscv-bge riscv-blt))
       ((and (cond-is-equal condition) (not (cond-is-signed condition)))
        (cons riscv-bgeu riscv-bltu))
       ((and (not (cond-is-equal condition)) (cond-is-signed condition))
        (cons riscv-bgt riscv-ble))
       ((and (not (cond-is-equal condition)) (not (cond-is-signed condition)))
        (cons riscv-bgtu riscv-bleu))))
    ((not-equal lesser)
     (flip (riscv-branch-instrs (invert-condition condition))))
    (else
      (compiler-internal-error
        "riscv-branch-instrs - Unknown condition: " condition))))

(define (riscv-cmp-jump-instr cgc test loc-true loc-false #!optional (opnds-width #f))
  (let ((opnd1 (test-operand1 test))
        (opnd2 (test-operand2 test))
        (condition (test-condition test)))
    (let ((instrs (riscv-branch-instrs condition)))
      (load-multiple-if-necessary
        cgc
        '((reg) (reg))
        (list opnd1 opnd2)
        (lambda (reg1 reg2)
          (cond ((and loc-true loc-false)
                 ((car instrs) cgc reg1 reg2 (make-riscv-opnd loc-true))
                 (riscv-j cgc (make-riscv-opnd loc-false)))
                ((and loc-true (not loc-false))
                 ((car instrs) cgc reg1 reg2 (make-riscv-opnd loc-true)))
                ((and (not loc-true) loc-false)
                 ((cdr instrs) cgc reg1 reg2 (make-riscv-opnd loc-false)))))))))

(define (riscv-cmp-move-instr cgc condition dest opnd1 opnd2 true-opnd false-opnd #!optional (opnds-width #f))
  (compiler-internal-error "TODO riscv-cmp-move-instr"))

;;------------------------------------------------------------------------------

;; Backend routines

(define (riscv-routines)
  (make-routine-dictionnary
    am-default-poll
    am-default-set-nargs
    am-default-check-nargs
    (am-default-allocate-memory
      (lambda (cgc dest-reg base-reg offset)
        (am-add cgc dest-reg base-reg (int-opnd offset))))
    am-default-place-extra-data))

;;------------------------------------------------------------------------------

;; Primitives

(define riscv-prim-**fixnum?
  (const-nargs-prim 1 2 '((reg))
    (lambda (cgc result-action args arg1 temp1 temp2)
      (am-mov cgc temp1 (int-opnd type-tag-mask))
      (riscv-and cgc temp2 arg1 temp1) ; XXX
      (am-cond-return cgc result-action
        (lambda (cgc lbl) (riscv-beq cgc temp1 temp2 (make-riscv-opnd lbl)))
        (lambda (cgc lbl) (riscv-bne cgc temp1 temp2 (make-riscv-opnd lbl)))
        true-opnd:  (int-opnd (imm-encode #t))
        false-opnd: (int-opnd (imm-encode #f))))))

(define riscv-prim-**pair?
  (const-nargs-prim 1 2 '((reg))
    (lambda (cgc result-action args arg1 temp1 temp2)
      (am-mov cgc temp1 (int-opnd type-tag-mask))
      (riscv-not cgc temp2 arg1)
      (riscv-and cgc temp2 temp1 temp2) ; XXX
      (am-cond-return cgc result-action
        (lambda (cgc lbl) (riscv-beq cgc temp1 temp2 (make-riscv-opnd lbl)))
        (lambda (cgc lbl) (riscv-bne cgc temp1 temp2 (make-riscv-opnd lbl)))
        true-opnd:  (int-opnd (imm-encode #t))
        false-opnd: (int-opnd (imm-encode #f))))))

(define riscv-prim-**special?
  (const-nargs-prim 1 2 '((reg))
    (lambda (cgc result-action args arg1 temp1 temp2)
      (am-mov cgc temp1 (int-opnd (type-tag 'special)))
      (riscv-andi cgc temp2 arg1 (riscv-imm-int type-tag-mask)) ; XXX
      (am-cond-return cgc result-action
        (lambda (cgc lbl) (riscv-beq cgc temp1 temp2 (make-riscv-opnd lbl)))
        (lambda (cgc lbl) (riscv-bne cgc temp1 temp2 (make-riscv-opnd lbl)))
        true-opnd:  (int-opnd (imm-encode #t))
        false-opnd: (int-opnd (imm-encode #f))))))

(define riscv-prim-**mem-allocated?
  (const-nargs-prim 1 2 '((reg))
    (lambda (cgc result-action args arg1 temp1 temp2)
      (am-mov cgc temp1 (int-opnd (bitwise-and (type-tag 'subtyped) (type-tag 'pair))))
      (riscv-and cgc temp2 arg1 temp1) ; XXX
      (am-cond-return cgc result-action
        (lambda (cgc lbl) (riscv-beq cgc temp1 temp2 (make-riscv-opnd lbl)))
        (lambda (cgc lbl) (riscv-bne cgc temp1 temp2 (make-riscv-opnd lbl)))
        true-opnd:  (int-opnd (imm-encode #t))
        false-opnd: (int-opnd (imm-encode #f))))))

(define riscv-prim-**char?
  (const-nargs-prim 1 2 '((reg))
    (lambda (cgc result-action args arg1 temp1 temp2)
      (let ((test-int
              (- (type-tag 'special) (expt 2 (- (get-word-width-bits cgc) 1)))))
        (am-mov cgc temp1 (int-opnd test-int))
        (riscv-and cgc temp1 arg1 temp1)
        (am-mov cgc temp2 (int-opnd (type-tag 'special)))
        (am-cond-return cgc result-action
          (lambda (cgc lbl) (riscv-beq cgc temp1 temp2 (make-riscv-opnd lbl)))
          (lambda (cgc lbl) (riscv-bne cgc temp1 temp2 (make-riscv-opnd lbl)))
          true-opnd:  (int-opnd (imm-encode #t))
          false-opnd: (int-opnd (imm-encode #f)))))))

(define (riscv-prim-**boolean-or? desc)
  (const-nargs-prim 1 1 '((reg))
    (lambda (cgc result-action args arg1 tmp1)
      (let ((test-int (+ ((imm-encoder desc)) (- type-tag-mask (desc-type-tag desc)))))
        (riscv-andi cgc tmp1 arg1 (riscv-imm-int test-int))
        (am-if-eq cgc tmp1 (int-opnd ((imm-encoder desc)))
          (lambda (cgc) (am-return-const cgc result-action #t))
          (lambda (cgc) (am-return-const cgc result-action #f))
          #f
          (get-word-width-bits cgc))))))

(define riscv-prim-**subtyped?
  (const-nargs-prim 1 2 '((reg))
    (lambda (cgc result-action args arg1 tmp1 tmp2)
      (am-mov cgc tmp1 (int-opnd (type-tag 'subtyped)))
      (riscv-andi cgc tmp2 arg1 (riscv-imm-int type-tag-mask))
      (am-cond-return cgc result-action
        (lambda (cgc lbl) (riscv-beq cgc tmp1 tmp2 (make-riscv-opnd lbl)))
        (lambda (cgc lbl) (riscv-bne cgc tmp1 tmp2 (make-riscv-opnd lbl)))
        true-opnd:  (int-opnd (imm-encode #t))
        false-opnd: (int-opnd (imm-encode #f))))))

(define (riscv-prim-**subtype? subtype-desc) ; XXX
  (const-nargs-prim 1 2 '((reg))
    (lambda (cgc result-action args arg1 tmp1 tmp2)
      (let ((width (get-word-width-bits cgc)))
        (am-mov cgc tmp1 (int-opnd (type-tag 'subtyped)))
        (riscv-andi cgc tmp2 arg1 (riscv-imm-int type-tag-mask))
        (am-cond-return cgc result-action
          (lambda (cgc lbl)
            (riscv-bne cgc tmp1 tmp2 (make-riscv-opnd lbl))
            (am-mov cgc tmp1 arg1)
            (am-mov cgc tmp1 (opnd-with-offset tmp1 (- 0 (type-tag 'subtyped) width width)))
            (riscv-andi cgc tmp1 tmp1 (riscv-imm-int subtype-tag-mask))
            (am-mov cgc tmp2 (int-opnd (subtype-tag (ref-subtype subtype-desc))))
            (riscv-bne cgc tmp1 tmp2 (make-riscv-opnd lbl)))
          (lambda (cgc lbl)
            (riscv-bne cgc tmp1 tmp2 (make-riscv-opnd lbl))
            (am-mov cgc tmp1 arg1)
            (am-mov cgc tmp1 (opnd-with-offset tmp1 (- 0 (type-tag 'subtyped) width width)))
            (riscv-andi cgc tmp1 tmp1 (riscv-imm-int subtype-tag-mask))
            (am-mov cgc tmp2 (int-opnd (subtype-tag (ref-subtype subtype-desc))))
            (riscv-bne cgc tmp1 tmp2 (make-riscv-opnd lbl)))
          true-opnd:  (int-opnd (imm-encode #f))
          false-opnd: (int-opnd (imm-encode #t)))))))

(define riscv-prim-**fx+
  (foldl-prim
    (lambda (cgc accum opnd) (am-add cgc accum accum opnd))
    allowed-opnds: '(reg mem int)
    allowed-opnds-accum: '(reg mem)
    start-value: 0
    start-value-null?: #t
    reduce-1: am-mov
    commutative: #t))

(define riscv-prim-**fx+? ; XXX
  (const-nargs-prim 2 1 '((reg))
    (lambda (cgc result-action args arg1 arg2 tmp1)
      (am-add cgc tmp1 arg1 arg2)
      (am-cond-return cgc result-action
        (lambda (cgc lbl)
          (riscv-slt cgc arg1 tmp1 arg1)
          (riscv-sltz cgc arg2 arg2)
          (riscv-beq cgc arg1 arg2 (make-riscv-opnd lbl)))
        (lambda (cgc lbl)
          (riscv-slt cgc arg1 tmp1 arg1)
          (riscv-sltz cgc arg2 arg2)
          (riscv-bne cgc arg1 arg2 (make-riscv-opnd lbl)))
        true-opnd:  tmp1 ; XXX
        false-opnd: (int-opnd (imm-encode #f))))))

(define riscv-prim-**fx-
  (foldl-prim
    (lambda (cgc accum opnd) (am-sub cgc accum accum opnd))
    allowed-opnds: '(reg mem int)
    allowed-opnds-accum: '(reg mem)
    ; start-value: 0 ;; Start the fold on the first operand
    reduce-1: (lambda (cgc dst opnd) (am-sub cgc dst (riscv-zero) opnd))
    commutative: #f))

(define riscv-prim-**fx-? ; XXX
  (const-nargs-prim 2 1 '((reg))
    (lambda (cgc result-action args arg1 arg2 tmp1)
      (am-sub cgc tmp1 arg1 arg2)
      (am-cond-return cgc result-action
        (lambda (cgc lbl)
          (riscv-slt cgc arg1 tmp1 arg1)
          (riscv-sltz cgc arg2 arg2)
          (riscv-beq cgc arg1 arg2 (make-riscv-opnd lbl)))
        (lambda (cgc lbl)
          (riscv-slt cgc arg1 tmp1 arg1)
          (riscv-sltz cgc arg2 arg2)
          (riscv-bne cgc arg1 arg2 (make-riscv-opnd lbl)))
        true-opnd:  tmp1 ; XXX
        false-opnd: (int-opnd (imm-encode #f))))))

(define (riscv-compare-prim condition)
  (foldl-compare-prim
    (lambda (cgc opnd1 opnd2 true-label false-label)
      (am-compare-jump cgc
        (mk-test condition opnd1 opnd2)
        false-label true-label
        (get-word-width-bits cgc)))
    allowed-opnds1: '(reg mem)
    allowed-opnds2: '(reg int)))


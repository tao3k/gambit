;;;----------------------------------------------------------------------------

;;; ARM instructions: MOVW and MOVT.

;; Note these are ARMv7 instructions.

(define (arm-instr-movw-movt cgc rd imm16 op)

  ; (arm-assert-arm-mode cgc)

  (assert (arm-reg? rd)
          "first operand must be a register" rd)

  (let ((d (arm-reg-field rd)))

    (asm-16-le cgc
               (fx+ (fxarithmetic-shift-right (fxand #xf000 imm16) 12)
                    (fxarithmetic-shift-right (fxand #x0800 imm16) 1)
                    (fxarithmetic-shift-left op 7)
                    #xf240))

    (asm-16-le cgc
               (fx+ (fxand #xff imm16)
                    (fxarithmetic-shift-left d 8)
                    (fxarithmetic-shift-left (fxand #x700 imm16) 4))))

  (if (codegen-context-listing-format cgc)
      (arm-listing cgc
                   (vector-ref
                    '#("movw" "movt")
                    op)
                   rd
                   (arm-imm-int imm16))))

(define (arm-movw cgc rd imm16)
  (arm-instr-movw-movt cgc rd imm16 0))

(define (arm-movt cgc rd imm16)
  (arm-instr-movw-movt cgc rd imm16 1))

;;;----------------------------------------------------------------------------

#|

;;; ARM instructions: ADDW and SUBW.

;(define (arm-addw cgc rd rn imm12)
;1111 0i10 0000 nnnn 0iii dddd iiii iiii

;(define (arm-subw cgc rd rn imm12)
;1111 0i10 1010 nnnn 0iii dddd iiii iiii

;;;----------------------------------------------------------------------------

;;; THUMB instructions: ANDS, EORS, LSLS, LSRS, ASRS, ADCS, SBCS,
;;; RORS, TSTS, NEGS, CMPS, CMNS, ORRS, MULS, BICS, and MVNS.

(define (thumb-alu-instruction cgc rd rs instr)

  (arm-assert-thumb-mode cgc)

  (assert (and (arm-reg? rd)
               (arm-low-reg? rd))
          "first operand must be a low register" rd)

  (assert (and (arm-reg? rs)
               (arm-low-reg? rs))
          "second operand must be a low register" rs)

  (let* ((d (arm-reg-field rd))
         (s (arm-reg-field rs)))

    (asm-16-le cgc
               (fx+ d
                    (fxarithmetic-shift-left s 3)
                    (fxarithmetic-shift-left instr 6)
                    #x4000)))

  (if (codegen-context-listing-format cgc)
      (arm-listing cgc
                   (thumb-alu-instruction-name instr)
                   rd
                   rs)))

;;;----------------------------------------------------------------------------

;;; THUMB instruction: MOV.

(define (thumb-mov cgc rd rm)

  (arm-assert-thumb-mode cgc)

  (assert (arm-reg? rd)
          "first operand must be a register" rd)

  (assert (arm-reg? rm)
          "second operand must be a register" rm)

  (let* ((d (arm-reg-field rd))
         (m (arm-reg-field rm)))

    (asm-16-le cgc
               (fx+ (fxand d 7)
                    (fxarithmetic-shift-left (fxand d 8) 4)
                    (fxarithmetic-shift-left m 3)
                    #x4600)))

  (if (codegen-context-listing-format cgc)
      (arm-listing cgc
                   "mov"
                   rd
                   rm)))

;;;----------------------------------------------------------------------------

;;; THUMB instruction: BX.

(define (thumb-bx cgc rm)

  (arm-assert-thumb-mode cgc)

  (assert (arm-reg? rm)
          "first operand must be a register" rm)

  (let ((m (arm-reg-field rm)))

    (asm-16-le cgc
               (fx+ (fxarithmetic-shift-left m 3)
                    #x4700)))

  (if (codegen-context-listing-format cgc)
      (arm-listing cgc
                   "bx"
                   rm)))

;;;----------------------------------------------------------------------------

;;; THUMB instructions: ADDS and SUBS.

(define (thumb-instr-adds-subs-reg cgc rd rs rn op)

  (arm-assert-thumb-mode cgc)

  (assert (and (arm-reg? rd)
               (arm-low-reg? rd))
          "first operand must be a low register" rd)

  (assert (and (arm-reg? rs)
               (arm-low-reg? rs))
          "second operand must be a low register" rs)

  (assert (and (arm-reg? rn)
               (arm-low-reg? rn))
          "third operand must be a low register" rn)

  (let* ((d (arm-reg-field rd))
         (s (arm-reg-field rs))
         (n (arm-reg-field rn)))

    (asm-16-le cgc
               (fx+ d
                    (fxarithmetic-shift-left s 3)
                    (fxarithmetic-shift-left n 6)
                    (fxarithmetic-shift-left op 9)
                    #x1800)))

  (if (codegen-context-listing-format cgc)
      (arm-listing cgc
                   (vector-ref
                    '#("adds" "subs")
                    op)
                   rd
                   rs
                   rn)))

(define (thumb-adds cgc rd rs rn)
  (thumb-instr-adds-subs-reg cgc rd rs rn 0))

(define (thumb-subs cgc rd rs rn)
  (thumb-instr-adds-subs-reg cgc rd rs rn 1))

(define (thumb-instr-adds-subs-imm3 cgc rd rs imm3 op)

  (arm-assert-thumb-mode cgc)

  (assert (and (arm-reg? rd)
               (arm-low-reg? rd))
          "first operand must be a low register" rd)

  (assert (and (arm-reg? rs)
               (arm-low-reg? rs))
          "second operand must be a low register" rs)

  ;; TODO: check imm3

  (let* ((d (arm-reg-field rd))
         (s (arm-reg-field rs)))

    (asm-16-le cgc
               (fx+ d
                    (fxarithmetic-shift-left s 3)
                    (fxarithmetic-shift-left imm3 6)
                    (fxarithmetic-shift-left op 9)
                    #x1c00)))

  (if (codegen-context-listing-format cgc)
      (arm-listing cgc
                   (vector-ref
                    '#("adds" "subs")
                    op)
                   rd
                   rs
                   (string-append "#" (number->string imm3)))))

(define (thumb-adds-imm3 cgc rd rs imm3)
  (thumb-instr-adds-subs-imm3 cgc rd rs imm3 0))

(define (thumb-subs-imm3 cgc rd rs imm3)
  (thumb-instr-adds-subs-imm3 cgc rd rs imm3 1))

;;;----------------------------------------------------------------------------


(define (thumb-movs cgc rd n)
  (asm-8 cgc n)
  (asm-8 cgc (fx+ #x20 rd))
  "movs r3, #255")

(define (thumb-adds cgc rd rs n)
  (number->string (+ (fx+ (fxarithmetic-shift-left n 6)
                  (fxarithmetic-shift-left rs 3)
                  rd)
(* 256
               (fx+ #x1c (fxarithmetic-shift-right n 1))))
16))

(define (thumb-adds cgc rd rs n)
  (asm-8 cgc (fx+ (fxarithmetic-shift-left n 6)
                  (fxarithmetic-shift-left rs 3)
                  rd))
  (asm-8 cgc (fx+ #x1c (fxarithmetic-shift-right n 2)))
  "adds r1, r2, #7")

(define (thumb-instr-mov-cmp-add-sub-imm cgc op rd offset8)

  (asm-16-le cgc
             (fx+ offset8
                  (fxarithmetic-shift-left rd 8)
                  (fxarithmetic-shift-left op 11)
                  #x2000))

  (if '(asm-code-block-listing? cgc)
      (asm-listing
       cgc
       (thumb-instr-format (vector-ref
                            '#("mov" "cmp" "add" "sub")
                            op)
                           rd
                           (string-append "#" (number->string offset8))))))

(define (thumb-mov-imm cgc rd offset8)
  (thumb-instr-mov-cmp-add-sub-imm cgc 0 rd offset8))

(define (thumb-cmp-imm cgc rd offset8)
  (thumb-instr-mov-cmp-add-sub-imm cgc 1 rd offset8))

(define (thumb-add-imm cgc rd offset8)
  (thumb-instr-mov-cmp-add-sub-imm cgc 2 rd offset8))

(define (thumb-sub-imm cgc rd offset8)
  (thumb-instr-mov-cmp-add-sub-imm cgc 3 rd offset8))

|#

;;;============================================================================

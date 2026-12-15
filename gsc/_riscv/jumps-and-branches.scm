(define (riscv-jal* cgc offset)
  (riscv-jal cgc (riscv-x1) offset))
(define (riscv-jr cgc rs)
  (riscv-jalr cgc (riscv-x0) rs (riscv-imm-int 0)))
(define (riscv-jalr* cgc rs)
  (riscv-jalr cgc (riscv-x1) rs (riscv-imm-int 0)))
(define (riscv-ret cgc)
  (riscv-jalr cgc (riscv-x0) (riscv-x1) (riscv-imm-int 0)))
; XXX Repetition
(define (riscv-call cgc offset)
  (riscv-auipc cgc (riscv-x6)
               (riscv-imm-int (fxand (riscv-imm-int-value offset) #xfffff000) 'U)) ; XXX
  (riscv-jalr cgc (riscv-x1) (riscv-x6)
              (riscv-imm-int (fxand (riscv-imm-int-value offset) #xfff)))) ; XXX
(define (riscv-tail cgc offset)
  (riscv-auipc cgc (riscv-x6)
               (riscv-imm-int (fxand (riscv-imm-int-value offset) #xfffff000) 'U)) ; XXX
  (riscv-jalr cgc (riscv-x0) (riscv-x6)
              (riscv-imm-int (fxand (riscv-imm-int-value offset) #xfff)))) ; XXX

;; TODO Pseudoinstructions for accessing control and status registers

;;;----------------------------------------------------------------------------

;;; RISC-V R-type instructions: ADD, SUB, SLL, SLT, SLTU, XOR, SRL, SRA, OR, AND,
;;; ADDW, SUBW, SLLW, SRLW, SRAW.

(define (riscv-add cgc rd rs1 rs2)
  (riscv-type-r cgc rd rs1 rs2 #x0000))

(define (riscv-sub cgc rd rs1 rs2)
  (riscv-type-r cgc rd rs1 rs2 #x0000 #x33 #x40000000))

(define (riscv-sll cgc rd rs1 rs2)
  (riscv-type-r cgc rd rs1 rs2 #x1000))

(define (riscv-slt cgc rd rs1 rs2)
  (riscv-type-r cgc rd rs1 rs2 #x2000))

(define (riscv-sltu cgc rd rs1 rs2)
  (riscv-type-r cgc rd rs1 rs2 #x3000))

(define (riscv-xor cgc rd rs1 rs2)
  (riscv-type-r cgc rd rs1 rs2 #x4000))

(define (riscv-srl cgc rd rs1 rs2)
  (riscv-type-r cgc rd rs1 rs2 #x5000))

(define (riscv-sra cgc rd rs1 rs2)
  (riscv-type-r cgc rd rs1 rs2 #x5000 #x33 #x40000000))

(define (riscv-or cgc rd rs1 rs2)
  (riscv-type-r cgc rd rs1 rs2 #x6000))

(define (riscv-and cgc rd rs1 rs2)
  (riscv-type-r cgc rd rs1 rs2 #x7000))

(define (riscv-addw cgc rd rs1 rs2)
  (riscv-assert-64bit-mode cgc)
  (riscv-type-r cgc rd rs1 rs2 #x0000 #x3b))

(define (riscv-subw cgc rd rs1 rs2)
  (riscv-assert-64bit-mode cgc)
  (riscv-type-r cgc rd rs1 rs2 #x0000 #x3b #x40000000))

(define (riscv-sllw cgc rd rs1 rs2)
  (riscv-assert-64bit-mode cgc)
  (riscv-type-r cgc rd rs1 rs2 #x1000 #x3b))

(define (riscv-srlw cgc rd rs1 rs2)
  (riscv-assert-64bit-mode cgc)
  (riscv-type-r cgc rd rs1 rs2 #x5000 #x3b))

(define (riscv-sraw cgc rd rs1 rs2)
  (riscv-assert-64bit-mode cgc)
  (riscv-type-r cgc rd rs1 rs2 #x5000 #x3b #x40000000))

(define (riscv-type-r cgc rd rs1 rs2 funct3 #!optional (opcode #x33) (funct7 #x0))

  (assert (and (riscv-reg? rd)
               (riscv-reg? rs1)
               (riscv-reg? rs2))
          "invalid operands")

  (asm-32-le cgc
             (fx+ opcode
                  (fxarithmetic-shift
                    (riscv-reg-field rd)
                    7)
                  funct3
                  (fxarithmetic-shift
                    (riscv-reg-field rs1)
                    15)
                  (fxarithmetic-shift
                    (riscv-reg-field rs2)
                    20)
                  funct7))

  (if (codegen-context-listing-format cgc)
      (riscv-listing cgc
                     (list (vector-ref
                             (if (fx= funct7 #x0)
                                 #("add" "sll" "slt" "sltu" "xor" "srl" "or" "and")
                                 #("sub" "???" "???" "????" "???" "sra" "??" "???"))
                             (fxarithmetic-shift funct3 -12))
                           (if (fx= opcode #x3b) "w" ""))
                     rd
                     rs1
                     rs2)))

;;;----------------------------------------------------------------------------

;;; RISC-V I-type instructions: JALR, LB, LH, LW, LBU, LHU, ADDI, SLTI, SLTIU,
;;; XORI, ORI, ANDI, SLLI, SRLI, SRAI, LWU, LD, ADDIW, SLLIW, SRLIW, SRAIW.

(define (riscv-jalr cgc rd rs1 imm)
  (riscv-type-i cgc rd rs1 imm #x0000 #x67)
  (if (codegen-context-listing-format cgc)
      (riscv-listing cgc "jalr" rd rs1 imm)))

(define (riscv-lb cgc rd rs1 imm)
  (riscv-type-i cgc rd rs1 imm #x0000 #x03))

(define (riscv-lh cgc rd rs1 imm)
  (riscv-type-i cgc rd rs1 imm #x1000 #x03))

(define (riscv-lw cgc rd rs1 imm)
  (riscv-type-i cgc rd rs1 imm #x2000 #x03))

(define (riscv-lbu cgc rd rs1 imm)
  (riscv-type-i cgc rd rs1 imm #x4000 #x03))

(define (riscv-lhu cgc rd rs1 imm)
  (riscv-type-i cgc rd rs1 imm #x5000 #x03))

(define (riscv-addi cgc rd rs1 imm)
  (riscv-type-i cgc rd rs1 imm #x0000))

(define (riscv-slti cgc rd rs1 imm)
  (riscv-type-i cgc rd rs1 imm #x2000))

(define (riscv-sltiu cgc rd rs1 imm)
  (riscv-type-i cgc rd rs1 imm #x3000))

(define (riscv-xori cgc rd rs1 imm)
  (riscv-type-i cgc rd rs1 imm #x4000))

(define (riscv-ori cgc rd rs1 imm)
  (riscv-type-i cgc rd rs1 imm #x6000))

(define (riscv-andi cgc rd rs1 imm)
  (riscv-type-i cgc rd rs1 imm #x7000))

(define (riscv-slli cgc rd rs1 shamt) ; XXX
  (assert (and (fx>= shamt 0) (fx< shamt (riscv-word-width cgc)))
          "improper shift amount")
  (riscv-type-i cgc rd rs1 (riscv-imm-int shamt) #x1000))

(define (riscv-srli cgc rd rs1 shamt) ; XXX
  (assert (and (fx>= shamt 0) (fx< shamt (riscv-word-width cgc)))
          "improper shift amount")
  (riscv-type-i cgc rd rs1 (riscv-imm-int shamt) #x5000))

(define (riscv-srai cgc rd rs1 shamt) ; XXX
  (assert (and (fx>= shamt 0) (fx< shamt (riscv-word-width cgc)))
          "improper shift amount")
  (riscv-type-i cgc rd rs1 (riscv-imm-int (fx+ #x400 shamt)) #x5000))

(define (riscv-lwu cgc rd rs1 imm)
  (riscv-assert-64bit-mode cgc)
  (riscv-type-i cgc rd rs1 imm #x6000 #x03))

(define (riscv-ld cgc rd rs1 imm)
  (riscv-assert-64bit-mode cgc)
  (riscv-type-i cgc rd rs1 imm #x3000 #x03))

(define (riscv-addiw cgc rd rs1 imm)
  (riscv-assert-64bit-mode cgc)
  (riscv-type-i cgc rd rs1 imm #x0000 #x1b))

(define (riscv-slliw cgc rd rs1 shamt) ; XXX
  (riscv-assert-64bit-mode cgc)
  (assert (and (fx>= shamt 0) (fx< shamt 32))
          "improper shift amount")
  (riscv-type-i cgc rd rs1 (riscv-imm-int shamt) #x1000 #x1b))

(define (riscv-srliw cgc rd rs1 shamt) ; XXX
  (riscv-assert-64bit-mode cgc)
  (assert (and (fx>= shamt 0) (fx< shamt 32))
          "improper shift amount")
  (riscv-type-i cgc rd rs1 (riscv-imm-int shamt) #x5000 #x1b))

(define (riscv-sraiw cgc rd rs1 shamt) ; XXX
  (riscv-assert-64bit-mode cgc)
  (assert (and (fx>= shamt 0) (fx< shamt 32))
          "improper shift amount")
  (riscv-type-i cgc rd rs1 (riscv-imm-int (fx+ #x400 shamt)) #x5000 #x1b))

(define (riscv-type-i cgc rd rs1 imm funct3 #!optional (opcode #x13))

  (assert (and (riscv-reg? rd)
               (riscv-reg? rs1)
               (riscv-imm? imm))
          "invalid operands")

  (assert (and (riscv-imm-int? imm)
               (eq? (riscv-imm-int-type imm) 'I))
          "incorrect immediate type")

  (asm-32-le cgc
             (fx+ opcode
                  (fxarithmetic-shift
                    (riscv-reg-field rd)
                    7)
                  funct3
                  (fxarithmetic-shift
                    (riscv-reg-field rs1)
                    15)
                  (riscv-imm->instr imm)))

  (if (codegen-context-listing-format cgc)
      (cond ((fx= opcode #x03)
             (riscv-listing cgc
                            (vector-ref
                              #("lb" "lh" "lw" "ld" "lbu" "lhu" "lwu")
                              (fxarithmetic-shift funct3 -12))
                            rd
                            (string-append (number->string (riscv-imm-int-value imm))
                                           "(" (riscv-register-name rs1) ")")))
            ((or (fx= opcode #x13) (fx= opcode #x1b)) ; XXX
             (riscv-listing cgc
                            (list (vector-ref
                                    (vector "addi" "slli" "slti" "sltiu" "xori"
                                            (if (fxbit-set? 30 (riscv-imm-int-value imm)) "srai" "srli")
                                            "ori" "andi")
                                    (fxarithmetic-shift funct3 -12))
                                  (if (fx= opcode #x1b) "w" ""))
                            rd
                            rs1
                            (if (or (fx= funct3 #x1000) (fx= funct3 #x5000))
                                (fxand (if (and (riscv-64bit-mode? cgc) (fx= opcode #x13)) #x3f #x1f)
                                       (fxarithmetic-shift (riscv-imm-int-value imm) -20))
                                imm))))))

;;;----------------------------------------------------------------------------

;;; RISC-V S-type instructions: SB, SH, SW, SD.


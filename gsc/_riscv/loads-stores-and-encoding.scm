(define (riscv-sb cgc rs1 rs2 imm)
  (riscv-type-s cgc rs1 rs2 imm #x0000))

(define (riscv-sh cgc rs1 rs2 imm)
  (riscv-type-s cgc rs1 rs2 imm #x1000))

(define (riscv-sw cgc rs1 rs2 imm)
  (riscv-type-s cgc rs1 rs2 imm #x2000))

(define (riscv-sd cgc rs1 rs2 imm)
  (riscv-assert-64bit-mode cgc)
  (riscv-type-s cgc rs1 rs2 imm #x3000))

(define (riscv-type-s cgc rs1 rs2 imm funct3 #!optional (opcode #x23))

  (assert (and (riscv-reg? rs1)
               (riscv-reg? rs2)
               (riscv-imm? imm))
          "invalid operands")

  (assert (and (riscv-imm-int? imm)
               (eq? (riscv-imm-int-type imm) 'S))
          "incorrect immediate type")

  (asm-32-le cgc
             (fx+ opcode
                  funct3
                  (fxarithmetic-shift
                    (riscv-reg-field rs1)
                    15)
                  (fxarithmetic-shift
                    (riscv-reg-field rs2)
                    20)
                  (riscv-imm->instr imm)))

  (if (codegen-context-listing-format cgc)
      (riscv-listing cgc
                     (vector-ref
                       #("sb" "sh" "sw" "sd")
                       (fxarithmetic-shift funct3 -12))
                     rs2
                     (string-append (number->string (riscv-imm-int-value imm))
                                    "(" (riscv-register-name rs1) ")"))))

;;;----------------------------------------------------------------------------

;;; RISC-V B-type instructions: BEQ, BNE, BLT, BGE, BLTU, BGEU.

(define (riscv-beq cgc rs1 rs2 imm)
  (riscv-type-b cgc rs1 rs2 imm #x0000))

(define (riscv-bne cgc rs1 rs2 imm)
  (riscv-type-b cgc rs1 rs2 imm #x1000))

(define (riscv-blt cgc rs1 rs2 imm)
  (riscv-type-b cgc rs1 rs2 imm #x4000))

(define (riscv-bge cgc rs1 rs2 imm)
  (riscv-type-b cgc rs1 rs2 imm #x5000))

(define (riscv-bltu cgc rs1 rs2 imm)
  (riscv-type-b cgc rs1 rs2 imm #x6000))

(define (riscv-bgeu cgc rs1 rs2 imm)
  (riscv-type-b cgc rs1 rs2 imm #x7000))

(define (riscv-type-b cgc rs1 rs2 imm funct3 #!optional (opcode #x63))

  (define (label-dist self imm)
    (fx- (asm-label-pos (riscv-imm-lbl-label imm))
         (fx+ self (riscv-imm-lbl-offset imm))))

  (define (instr-code imm)
    (asm-32-le cgc
               (fx+ opcode
                    funct3
                    (fxarithmetic-shift
                      (riscv-reg-field rs1)
                      15)
                    (fxarithmetic-shift
                      (riscv-reg-field rs2)
                      20)
                    (riscv-imm->instr imm))))

  (assert (and (riscv-reg? rs1)
               (riscv-reg? rs2)
               (riscv-imm? imm))
          "invalid operands")

  (assert (or (riscv-imm-lbl? imm)
              (and (riscv-imm-int? imm)
                   (eq? (riscv-imm-int-type imm) 'B)))
          "incorrect immediate type")

  (if (riscv-imm-int? imm)
      (instr-code imm)
      (asm-at-assembly cgc
                       (lambda (cgc self)
                         4) ; XXX
                       (lambda (cgc self)
                         (let* ((dist (label-dist self imm))
                                (imm (riscv-imm-int dist 'B))) ; XXX

                           (assert (and (fx>= dist -4096) (fx<= dist 4094))
                                   "branch label too far")

                           (instr-code imm)))))

  (if (codegen-context-listing-format cgc)
      (riscv-listing cgc
                     (vector-ref
                       #("beq" "bne" "????" "????"
                         "blt" "bge" "bltu" "bgeu")
                       (fxarithmetic-shift funct3 -12))
                     rs1
                     rs2
                     imm)))

;;;----------------------------------------------------------------------------

;;; RISC-V U-type instructions: LUI, AUIPC.

(define (riscv-lui cgc rd imm)
  (riscv-type-u cgc rd imm #x37)
  (if (codegen-context-listing-format cgc)
      (riscv-listing cgc "lui" rd imm)))

(define (riscv-auipc cgc rd imm)
  (riscv-type-u cgc rd imm #x17)
  (if (codegen-context-listing-format cgc)
      (riscv-listing cgc "auipc" rd imm)))

(define (riscv-type-u cgc rd imm opcode)

  (assert (and (riscv-reg? rd)
               (riscv-imm? imm))
          "invalid operands")

  (assert (and (riscv-imm-int? imm)
               (eq? (riscv-imm-int-type imm) 'U))
          "incorrect immediate type")

  (asm-32-le cgc
             (fx+ opcode
                  (fxarithmetic-shift
                    (riscv-reg-field rd)
                    7)
                  (riscv-imm->instr imm))))

;;;----------------------------------------------------------------------------

;;; RISC-V J-type instructions: JAL.

(define (riscv-jal cgc rd imm)
  (riscv-type-j cgc rd imm #x6f)
  (if (codegen-context-listing-format cgc)
      (riscv-listing cgc "jal" rd imm)))

(define (riscv-type-j cgc rd imm opcode)

  (define (label-dist self imm)
    (fx- (asm-label-pos (riscv-imm-lbl-label imm))
         (fx+ self (riscv-imm-lbl-offset imm))))

  (define (instr-code imm)
    (asm-32-le cgc
               (fx+ opcode
                    (fxarithmetic-shift
                      (riscv-reg-field rd)
                      7)
                    (riscv-imm->instr imm))))

  (assert (and (riscv-reg? rd)
               (riscv-imm? imm))
          "invalid operands")

  (assert (or (riscv-imm-lbl? imm)
              (and (riscv-imm-int? imm)
                   (eq? (riscv-imm-int-type imm) 'J)))
          "incorrect immediate type")

  (if (riscv-imm-int? imm)
      (instr-code imm)
      (asm-at-assembly cgc
                       (lambda (cgc self)
                         4) ; XXX
                       (lambda (cgc self)
                         (let* ((dist (label-dist self imm))
                                (imm (riscv-imm-int dist 'J))) ; XXX

                           (assert (and (fx>= dist -1048576) (fx<= dist 1048574))
                                   "branch label too far")

                           (instr-code imm))))))

;;;----------------------------------------------------------------------------

;;; RISC-V instructions: FENCE, FENCE.I, ECALL, EBREAK.

(define (riscv-fence cgc #!optional (pred #b1111) (succ #b1111)) ; XXX

  (define (print-iorw val)
    (string-append (if (fxbit-set? 3 val) "i" "")
                   (if (fxbit-set? 2 val) "o" "")
                   (if (fxbit-set? 1 val) "r" "")
                   (if (fxbit-set? 0 val) "w" "")))

  (assert (and (fx> pred 0) (fx< pred 16))
          "improper predecessor value")
  (assert (and (fx> succ 0) (fx< succ 16))
          "improper successor value")

  (asm-32-le cgc (fx+ #xf
                      (fxarithmetic-shift succ 20)
                      (fxarithmetic-shift pred 24)))

  (if (codegen-context-listing-format cgc)
      (riscv-listing cgc "fence" (print-iorw pred) (print-iorw succ))))

(define (riscv-fence.i cgc)
  (asm-32-le cgc #x100f)
  (if (codegen-context-listing-format cgc)
      (riscv-listing cgc "fence.i")))

(define (riscv-ecall cgc)
  (asm-32-le cgc #x73)
  (if (codegen-context-listing-format cgc)
      (riscv-listing cgc "ecall")))

(define (riscv-ebreak cgc)
  (asm-32-le cgc #x100073)
  (if (codegen-context-listing-format cgc)
      (riscv-listing cgc "ebreak")))

;;;----------------------------------------------------------------------------

;;; TODO RISC-V CSR instructions: CSRRW, CSRRS, CSRRC, CSRRWI, CSRRSI, CSRRCI.

;;;============================================================================

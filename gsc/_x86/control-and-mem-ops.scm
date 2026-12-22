;;;----------------------------------------------------------------------------

;;; X86 instruction: INT.

(define (x86-int cgc n)
  (asm-8 cgc #xcd) ;; opcode
  (asm-8 cgc n)
  (if (codegen-context-listing-format cgc)
      (x86-listing cgc
                   "int"
                   0
                   (x86-imm-int n 0))))

(define (x86-int3 cgc) ;; one byte encoding for "int 3"
  (asm-8 cgc #xcc) ;; opcode
  (if (codegen-context-listing-format cgc)
      (x86-listing cgc
                   "int"
                   0
                   (x86-imm-int 3 0))))

;;;----------------------------------------------------------------------------

;;; X86 instructions: SYSCALL, SYSRET, WRMSR, RDTSC, RDMSR, RDPMC,
;;; and CPUID.

(define (x86-syscall cgc) (x86-no-opnd-instr-esc cgc #x05))
(define (x86-sysret cgc)  (x86-no-opnd-instr-esc cgc #x07))
(define (x86-wrmsr cgc) (x86-no-opnd-instr-esc cgc #x30))
(define (x86-rdtsc cgc) (x86-no-opnd-instr-esc cgc #x31))
(define (x86-rdmsr cgc) (x86-no-opnd-instr-esc cgc #x32))
(define (x86-rdpmc cgc) (x86-no-opnd-instr-esc cgc #x33))
(define (x86-cpuid cgc) (x86-no-opnd-instr-esc cgc #xa2))

(define (x86-no-opnd-instr-esc cgc opcode)

  (x86-esc-opcode cgc) ;; escape opcode
  (asm-8 cgc opcode)   ;; opcode

  (if (codegen-context-listing-format cgc)
      (x86-listing cgc
                   (cond ((fx= opcode #x05)
                          "syscall")
                         ((fx= opcode #x07)
                          "sysret")
                         ((fx= opcode #xa2)
                          "cpuid")
                         (else ;; (fx<= opcode #x33)
                          (vector-ref
                           '#("wrmsr" "rdtsc" "rdmsr" "rdpmc")
                           (fx- opcode #x30))))
                   0)))

;;;----------------------------------------------------------------------------

;;; X86 instructions: JMP, CALL, JO, JNO, JB, JAE, JE, JNE, JBE, JA,
;;; JS, JNS, JP, JNP, JL, JGE, JLE, and JG.

;; Unconditional jump/call opcodes

(define x86-jmp-rel8-opcode   #xeb)
(define x86-jmp-rel32-opcode  #xe9)
(define x86-call-rel32-opcode #xe8)

;; Conditional jump opcodes (for the rel32 kind, add #x10 with #x0f opcode)

(define x86-jo-rel8-opcode   #x70)
(define x86-jno-rel8-opcode  #x71)
(define x86-jb-rel8-opcode   #x72)
;;(define x86-jnae-rel8-opcode x86-jb-rel8-opcode)
;;(define x86-jc-rel8-opcode   x86-jb-rel8-opcode)
(define x86-jae-rel8-opcode  #x73)
;;(define x86-jnb-rel8-opcode  x86-jae-rel8-opcode)
;;(define x86-jnc-rel8-opcode  x86-jae-rel8-opcode)
(define x86-je-rel8-opcode   #x74)
;;(define x86-jz-rel8-opcode   x86-je-rel8-opcode)
(define x86-jne-rel8-opcode  #x75)
;;(define x86-jnz-rel8-opcode  x86-jne-rel8-opcode)
(define x86-jbe-rel8-opcode  #x76)
;;(define x86-jna-rel8-opcode  x86-jbe-rel8-opcode)
(define x86-ja-rel8-opcode   #x77)
;;(define x86-jnbe-rel8-opcode x86-ja-rel8-opcode)
(define x86-js-rel8-opcode   #x78)
(define x86-jns-rel8-opcode  #x79)
(define x86-jp-rel8-opcode   #x7a)
;;(define x86-jpe-rel8-opcode  x86-jp-rel8-opcode)
(define x86-jnp-rel8-opcode  #x7b)
;;(define x86-jpo-rel8-opcode  x86-jnp-rel8-opcode)
(define x86-jl-rel8-opcode   #x7c)
;;(define x86-jnge-rel8-opcode x86-jl-rel8-opcode)
(define x86-jge-rel8-opcode  #x7d)
;;(define x86-jnl-rel8-opcode  x86-jge-rel8-opcode)
(define x86-jle-rel8-opcode  #x7e)
;;(define x86-jng-rel8-opcode  x86-jle-rel8-opcode)
(define x86-jg-rel8-opcode   #x7f)
;;(define x86-jnle-rel8-opcode x86-jg-rel8-opcode)

(define (x86-jmp cgc opnd)
  (if (asm-label? opnd)
      (x86-jump-label cgc opnd x86-jmp-rel8-opcode #f)
      (x86-jump-general cgc opnd 4)))

(define (x86-call cgc opnd)
  (if (asm-label? opnd)
      (x86-jump-label cgc opnd x86-call-rel32-opcode #f)
      (x86-jump-general cgc opnd 2)))

(define (x86-jo cgc label)  (x86-jump-label cgc label x86-jo-rel8-opcode #t))
(define (x86-jno cgc label) (x86-jump-label cgc label x86-jno-rel8-opcode #t))
(define (x86-jb cgc label)  (x86-jump-label cgc label x86-jb-rel8-opcode #t))
(define (x86-jae cgc label) (x86-jump-label cgc label x86-jae-rel8-opcode #t))
(define (x86-je cgc label)  (x86-jump-label cgc label x86-je-rel8-opcode #t))
(define (x86-jne cgc label) (x86-jump-label cgc label x86-jne-rel8-opcode #t))
(define (x86-jbe cgc label) (x86-jump-label cgc label x86-jbe-rel8-opcode #t))
(define (x86-ja cgc label)  (x86-jump-label cgc label x86-ja-rel8-opcode #t))
(define (x86-js cgc label)  (x86-jump-label cgc label x86-js-rel8-opcode #t))
(define (x86-jns cgc label) (x86-jump-label cgc label x86-jns-rel8-opcode #t))
(define (x86-jp cgc label)  (x86-jump-label cgc label x86-jp-rel8-opcode #t))
(define (x86-jnp cgc label) (x86-jump-label cgc label x86-jnp-rel8-opcode #t))
(define (x86-jl cgc label)  (x86-jump-label cgc label x86-jl-rel8-opcode #t))
(define (x86-jge cgc label) (x86-jump-label cgc label x86-jge-rel8-opcode #t))
(define (x86-jle cgc label) (x86-jump-label cgc label x86-jle-rel8-opcode #t))
(define (x86-jg cgc label)  (x86-jump-label cgc label x86-jg-rel8-opcode #t))

(define (x86-jump-label cgc label opcode labels-only)

  (define (listing width)
    (if (codegen-context-listing-format cgc)
        (x86-listing cgc
                     (cond ((fx= opcode x86-jmp-rel8-opcode)
                            "jmp")
                           ((fx= opcode x86-call-rel32-opcode)
                            "call")
                           (else
                            (vector-ref
                             '#("jo" "jno" "jb" "jae" "je" "jne" "jbe" "ja"
                                "js" "jns" "jp" "jnp" "jl" "jge" "jle" "jg")
                             (fx- opcode x86-jo-rel8-opcode))))
                     width
                     (asm-label-name label))))

  (define (label-dist label self offset)
    (fx- (asm-label-pos label)
         (fx+ self offset)))

  (assert (or (not labels-only)
              (asm-label? label))
          "Jump on condition on invalid operand" label)

  (asm-at-assembly

   cgc

   ;; short displacement (-128..127 bytes)

   (if (fx= opcode x86-call-rel32-opcode)
       (lambda (cb self)
         #f)
       (lambda (cb self)
         (let ((dist (label-dist label self 2)))
           (if (asm-signed8? dist)
               2
               #f))))
   (lambda (cb self)
     (let ((dist (label-dist label self 2)))
       (asm-8 cb opcode)              ;; opcode
       (asm-8 cb (fxand 255 dist)))   ;; 8 bit distance
     (listing 1))

   ;; 32 bit relative address

   (lambda (cb self)
     (cond ((or (fx= opcode x86-jmp-rel8-opcode)
                (fx= opcode x86-call-rel32-opcode))
            5)
           (else
            6)))
   (lambda (cb self)
     (let ((dist (label-dist label self 5)))
       (cond ((fx= opcode x86-jmp-rel8-opcode)
              (asm-8 cb x86-jmp-rel32-opcode) ;; opcode
              (asm-32-le cb dist))            ;; 32 bit distance
             ((fx= opcode x86-call-rel32-opcode)
              (asm-8 cb opcode)      ;; opcode
              (asm-32-le cb dist))   ;; 32 bit distance
             (else
              ;; opcode is for a conditional jump
              (x86-esc-opcode cb)            ;; escape opcode
              (asm-8 cb (fx+ #x10 opcode))   ;; opcode = #x80, #x81, etc
              (asm-32-le cb (fx- dist 1))))) ;; 32 bit distance
     (listing 0))))

(define (x86-jump-general cgc opnd field)

  (assert (or (not (x86-reg? opnd))
              (fx= (x86-reg-width opnd)
                   (x86-word-width cgc)))
          "invalid width register" opnd)

  (x86-opnd-prefix cgc 0 0 opnd #f)   ;; prefix (width is implicit)
  (asm-8 cgc #xff)                    ;; opcode
  (x86-opnd-modrm/sib cgc field opnd) ;; ModR/M

  (if (codegen-context-listing-format cgc)
      (x86-listing cgc
                   (if (fx= field 4) "jmp" "call")
                   -1
                   opnd)))

;;;----------------------------------------------------------------------------

;;; X86 instructions: SETO, SETNO, SETB, SETAE, SETE, SETNE, SETBE, SETA,
;;; SETS, SETNS, SETP, SETNP, SETL, SETGE, SETLE, and SETG.

;; Conditional set opcodes

(define (x86-seto cgc opnd)  (x86-set-cc cgc opnd   0))
(define (x86-setno cgc opnd) (x86-set-cc cgc opnd   1))
(define (x86-setb cgc opnd)  (x86-set-cc cgc opnd   2))
(define (x86-setae cgc opnd) (x86-set-cc cgc opnd   3))
(define (x86-sete cgc opnd)  (x86-set-cc cgc opnd   4))
(define (x86-setne cgc opnd) (x86-set-cc cgc opnd   5))
(define (x86-setbe cgc opnd) (x86-set-cc cgc opnd   6))
(define (x86-seta cgc opnd)  (x86-set-cc cgc opnd   7))
(define (x86-sets cgc opnd)  (x86-set-cc cgc opnd   8))
(define (x86-setns cgc opnd) (x86-set-cc cgc opnd   9))
(define (x86-setp cgc opnd)  (x86-set-cc cgc opnd  10))
(define (x86-setnp cgc opnd) (x86-set-cc cgc opnd  11))
(define (x86-setl cgc opnd)  (x86-set-cc cgc opnd  12))
(define (x86-setge cgc opnd) (x86-set-cc cgc opnd  13))
(define (x86-setle cgc opnd) (x86-set-cc cgc opnd  14))
(define (x86-setg cgc opnd)  (x86-set-cc cgc opnd  15))

(define (x86-set-cc cgc opnd cc)

  (define (listing opnd)
    (if (codegen-context-listing-format cgc)
        (x86-listing cgc
                     (vector-ref
                      '#("seto" "setno" "setb" "setae"
                         "sete" "setne" "setbe" "seta"
                         "sets" "setns" "setp" "setnp"
                         "setl" "setge" "setle" "setg")
                      cc)
                     opnd)))

  (x86-esc-opcode cgc)
  (asm-8 cgc (+ #x90 cc))  ;; opcode
  (x86-opnd-prefix cgc 0 0 opnd #f) ;; prefix (width is implicit)
  (x86-opnd-modrm/sib cgc 0 opnd) ;; ModR/M
  (listing opnd))

;;;----------------------------------------------------------------------------

;;; X86 instructions: PUSH and POP.

(define (x86-push cgc opnd)
  (x86-push-pop cgc opnd #x50))

(define (x86-pop cgc opnd)
  (x86-push-pop cgc opnd #x58))

(define (x86-push-pop cgc opnd op) ;; width is always width of stack pointer

  (define (listing opnd)
    (if (codegen-context-listing-format cgc)
        (x86-listing cgc
                     (if (fx= op #x50) "push" "pop")
                     (x86-word-width cgc)
                     (if (and #f ;; comment-out to avoid duplicate width qualifier in nasm format
                              (x86-imm-int? opnd))
                         (x86-imm-int (x86-imm-int-value opnd) 0)
                         opnd))))

  (define (immediate)
    (if (and (x86-imm-int? opnd)
             (asm-signed8? (x86-imm-int-value opnd)))
        (begin
          (asm-8 cgc #x6a) ;; opcode = #x6a
          (listing (x86-imm-encode cgc opnd 8)))
        (begin
          (asm-8 cgc #x68) ;; opcode = #x68
          (listing (x86-imm-encode cgc opnd 32)))))

  (define (register)
    (let ((field (x86-reg-field opnd)))

      (if (x86-reg32? opnd)
          (begin
            (x86-assert-32bit-mode cgc)
            (assert (fx< field 8)
                    "cannot push/pop extended registers in 32 bit mode"))
          (begin
            (x86-assert-64bit-mode cgc)
            (if (fx>= field 8)
                (asm-8 cgc #x41)))) ;; REX

      (asm-8 cgc (fx+ op ;; opcode = #x50-#x5f
                      (fxand 7 field))))

    (listing opnd))

  (define (general)

    (x86-opnd-prefix cgc 0 0 opnd #f) ;; prefix (width is implicit)

    (let ((field
           (if (fx= op #x50) ;; push?
               (begin
                 (asm-8 cgc #xff) ;; opcode = #xff
                 6)
               (begin
                 (asm-8 cgc #x8f) ;; opcode = #x8f
                 0))))
      (x86-opnd-modrm/sib cgc field opnd)) ;; ModR/M

    (listing opnd))

  (cond ((and (fx= op #x50) ;; push?
              (x86-imm? opnd))
         (immediate))
        ((x86-reg? opnd)
         (register))
        (else
         (general))))

;;;----------------------------------------------------------------------------

;;; X86 instructions: CWDE, CDQ, CBW, CWD, CDQE, and CQO.

(define (x86-cwde cgc) (x86-widen cgc 0))
(define (x86-cdq  cgc) (x86-widen cgc 1))
(define (x86-cbw  cgc) (x86-widen cgc 2))
(define (x86-cwd  cgc) (x86-widen cgc 3))
(define (x86-cdqe cgc) (x86-widen cgc 4))
(define (x86-cqo  cgc) (x86-widen cgc 5))

(define (x86-widen cgc op)

  (define (listing)
    (if (codegen-context-listing-format cgc)
        (x86-listing cgc
                     (vector-ref
                      '#("cwde" "cdq" "cbw" "cwd" "cdqe" "cqo")
                      op)
                     0))) ;; implicit width

  (cond ((fx>= op 4)
         (x86-assert-64bit-mode cgc)
         (asm-8 cgc #x48)) ;; REX prefix
        ((fx>= op 2)
         (asm-8 cgc #x66))) ;; operand size override prefix

  (asm-8 cgc (fx+ #x98 (fxand op 1)))

  (listing))

;;;----------------------------------------------------------------------------

;;; X86 instructions: ROL, ROR, RCL, RCR, SHL, SHR, and SAR.

(define (x86-rol cgc opnd1 opnd2 #!optional (width #f))
  (x86-shift cgc opnd1 opnd2 width 0))

(define (x86-ror cgc opnd1 opnd2 #!optional (width #f))
  (x86-shift cgc opnd1 opnd2 width 1))

(define (x86-rcl cgc opnd1 opnd2 #!optional (width #f))
  (x86-shift cgc opnd1 opnd2 width 2))

(define (x86-rcr cgc opnd1 opnd2 #!optional (width #f))
  (x86-shift cgc opnd1 opnd2 width 3))

(define (x86-shl cgc opnd1 opnd2 #!optional (width #f))
  (x86-shift cgc opnd1 opnd2 width 4))

(define (x86-shr cgc opnd1 opnd2 #!optional (width #f))
  (x86-shift cgc opnd1 opnd2 width 5))

(define (x86-sar cgc opnd1 opnd2 #!optional (width #f))
  (x86-shift cgc opnd1 opnd2 width 7))

(define (x86-shift cgc opnd1 opnd2 width op)

  (define (listing width)
    (if (codegen-context-listing-format cgc)
        (x86-listing cgc
                     (vector-ref
                      '#("rol" "ror" "rcl" "rcr" "shl" "shr" "???" "sar")
                      op)
                     width
                     opnd1
                     (x86-force-width
                      (if (x86-imm-int? opnd2)
                          (x86-imm-int (x86-imm-int-value opnd2) width)
                          opnd2)
                      0))))

  (define (general width)
    (x86-opnd-prefix-opnd cgc width opnd1) ;; prefix
    (cond ((x86-imm-int? opnd2)
           (let ((n (x86-imm-int-value opnd2)))
             (assert (and (>= n 0)
                          (<= n 255))
                     "immediate shift count out of range" n)
             (asm-8 cgc (fx+ (if (fx= n 1) #xd0 #xc0) ;; opcode
                             (if (fx= width 8) 0 1)))
             (x86-opnd-modrm/sib cgc op opnd1) ;; ModR/M
             (if (not (fx= n 1))
                 (asm-8 cgc n))))
          ((eqv? opnd2 (x86-cl))
           (asm-8 cgc (fx+ #xd2 ;; opcode
                           (if (fx= width 8) 0 1)))
           (x86-opnd-modrm/sib cgc op opnd1)) ;; ModR/M
          (else
           (error "invalid shift count operand" opnd2)))
    (listing width))

  (assert (if (x86-reg? opnd1)
              (or (not width)
                  (fx= (x86-reg-width opnd1) width))
              width)
          "missing or inconsistent operand width" width)

  (general (or width (x86-reg-width opnd1))))


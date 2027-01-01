;;;============================================================================
;;; File: "_t-native/x86-64.scm"
;;; Minimal, self-contained x86-64 instruction encoder for Gambit native .o.
;;;
;;; Gambit Clang preserve_none host ABI (verified bit-exact on x86_64-linux-gnu
;;; and x86_64-apple-macos14):
;;;   arg0 (ps) = r12, arg1 (pc) = r13, arg2 (fp) = r14, arg3 (r0) = r15,
;;;   arg4 (r1) = rdi, arg5 (r2) = rsi, arg6 (r3) = rdx, arg7 (r4) = rcx,
;;;   arg8 (hp) = r8.
;;;   Preserved by preserve_none callee: rsp, rbp.
;;;   Scratch GPRs: rax (0), r9 (9), r10 (10), r11 (11), rbx (3, leaf scratch).
;;;============================================================================

;; Physical x86-64 GPR encodings (0..15)
(define X64-RAX  0)
(define X64-RCX  1)
(define X64-RDX  2)
(define X64-RBX  3)
(define X64-RSP  4)
(define X64-RBP  5)
(define X64-RSI  6)
(define X64-RDI  7)
(define X64-R8   8)
(define X64-R9   9)
(define X64-R10 10)
(define X64-R11 11)
(define X64-R12 12)
(define X64-R13 13)
(define X64-R14 14)
(define X64-R15 15)

;; Semantic Gambit host-ABI register aliases
(define X64-PS  X64-R12)
(define X64-PC  X64-R13)
(define X64-FP  X64-R14)
(define X64-R0  X64-R15)
(define X64-R1  X64-RDI)
(define X64-R2  X64-RSI)
(define X64-R3  X64-RDX)
(define X64-R4  X64-RCX)
(define X64-HP  X64-R8)
(define X64-SCR X64-RBX) ;; Dedicated leaf-only scratch (never held across sub-evals)

;; Condition codes (low 4 bits of jcc / cmovcc / setcc)
(define X64-O   #x0) ;; overflow
(define X64-NO  #x1) ;; not overflow
(define X64-B   #x2) ;; unsigned <  (C/NAE)
(define X64-AE  #x3) ;; unsigned >= (NC/NB)
(define X64-E   #x4) ;; == (Z)
(define X64-NE  #x5) ;; != (NZ)
(define X64-BE  #x6) ;; unsigned <= (NA)
(define X64-A   #x7) ;; unsigned >  (NBE)
(define X64-S   #x8) ;; sign negative
(define X64-NS  #x9) ;; sign non-negative
(define X64-P   #xa) ;; parity (PF=1, unordered FP)
(define X64-NP  #xb) ;; not parity (PF=0, ordered FP)
(define X64-L   #xc) ;; signed <
(define X64-GE  #xd) ;; signed >=
(define X64-LE  #xe) ;; signed <=
(define X64-G   #xf) ;; signed >

(define (x64-imm8? v)  (and (>= v -128) (<= v 127)))
(define (x64-imm32? v) (and (>= v -2147483648) (<= v 2147483647)))
(define (x64-u32? v)   (and (>= v 0) (<= v #xffffffff)))

;; Emit REX prefix (always emitted when w=1, or any high register bit set,
;; or force?=#t for uniform byte-register encoding of sil/dil/spl/bpl).
(define (x64-rex b w reg idx rm #!optional (force? #f))
  (let ((r (arithmetic-shift (bitwise-and reg 8) -1))
        (x (arithmetic-shift (bitwise-and idx 8) -2))
        (bv (arithmetic-shift (bitwise-and rm 8) -3)))
    (if (or force? (= w 1) (not (= r 0)) (not (= x 0)) (not (= bv 0)))
        (nbuf-u8! b (bitwise-ior #x40 (arithmetic-shift w 3) r x bv)))))

(define (x64-modrm-reg b reg rm)
  (nbuf-u8! b (bitwise-ior #xc0
                           (arithmetic-shift (bitwise-and reg 7) 3)
                           (bitwise-and rm 7))))

;; Emit ModR/M (+ SIB if rm&7 == 4) + displacement for [base + disp].
;; Precondition: (x64-imm32? disp) is #t.
(define (x64-modrm-mem b reg base disp)
  (let ((r  (bitwise-and reg 7))
        (bm (bitwise-and base 7)))
    (cond
      ((and (= disp 0) (not (= bm 5)))
       (nbuf-u8! b (bitwise-ior (arithmetic-shift r 3) bm))
       (if (= bm 4) (nbuf-u8! b #x24)))
      ((x64-imm8? disp)
       (nbuf-u8! b (bitwise-ior #x40 (arithmetic-shift r 3) bm))
       (if (= bm 4) (nbuf-u8! b #x24))
       (nbuf-u8! b disp))
      (else
       (nbuf-u8! b (bitwise-ior #x80 (arithmetic-shift r 3) bm))
       (if (= bm 4) (nbuf-u8! b #x24))
       (nbuf-u32! b disp)))))

;; Emit ModR/M + SIB (+ disp) for [base + index * (1 << scale-lg) + disp].
;; Precondition: index != X64-RSP (4) and (x64-imm32? disp).
(define (x64-modrm-sib b reg base index scale-lg disp)
  (let ((r   (bitwise-and reg 7))
        (bm  (bitwise-and base 7))
        (im  (bitwise-and index 7))
        (sib (bitwise-ior (arithmetic-shift (bitwise-and scale-lg 3) 6)
                          (arithmetic-shift (bitwise-and index 7) 3)
                          (bitwise-and base 7))))
    (if (= index X64-RSP)
        (error "x64-modrm-sib: RSP cannot be index register"))
    (cond
      ((and (= disp 0) (not (= bm 5)))
       (nbuf-u8! b (bitwise-ior (arithmetic-shift r 3) 4))
       (nbuf-u8! b sib))
      ((x64-imm8? disp)
       (nbuf-u8! b (bitwise-ior #x40 (arithmetic-shift r 3) 4))
       (nbuf-u8! b sib)
       (nbuf-u8! b disp))
      (else
       (nbuf-u8! b (bitwise-ior #x80 (arithmetic-shift r 3) 4))
       (nbuf-u8! b sib)
       (nbuf-u32! b disp)))))

;; --- Moves & Immediates ---

(define (x64-mov b dst src)
  (if (not (= dst src))
      (begin
        (x64-rex b 1 src 0 dst)
        (nbuf-u8! b #x89)
        (x64-modrm-reg b src dst))))

;; Materialize any signed/unsigned 64-bit integer into dst.
(define (x64-mov-imm64 b dst val)
  (let ((u (bitwise-and val #xffffffffffffffff)))
    (cond
      ((= u 0)
       ;; xor r32, r32 (zero-extends to 64-bit, 2-3 bytes)
       (x64-rex b 0 dst 0 dst)
       (nbuf-u8! b #x31)
       (x64-modrm-reg b dst dst))
      ((<= u #xffffffff)
       ;; mov r32, imm32 (zero-extends to 64-bit, 5-6 bytes)
       (x64-rex b 0 0 0 dst)
       (nbuf-u8! b (+ #xb8 (bitwise-and dst 7)))
       (nbuf-u32! b u))
      ((and (>= val -2147483648) (<= val 2147483647))
       ;; mov r64, sign-extended imm32 (7 bytes)
       (x64-rex b 1 0 0 dst)
       (nbuf-u8! b #xc7)
       (x64-modrm-reg b 0 dst)
       (nbuf-u32! b val))
      (else
       ;; movabs r64, imm64 (10 bytes)
       (x64-rex b 1 0 0 dst)
       (nbuf-u8! b (+ #xb8 (bitwise-and dst 7)))
       (nbuf-u64! b u)))))

;; --- Integer ALU (64-bit) ---

(define (x64-alu-rr b op dst src)
  (x64-rex b 1 src 0 dst)
  (nbuf-u8! b op)
  (x64-modrm-reg b src dst))

(define (x64-alu-ri b ext dst imm)
  (cond
    ((x64-imm8? imm)
     (x64-rex b 1 0 0 dst)
     (nbuf-u8! b #x83)
     (x64-modrm-reg b ext dst)
     (nbuf-u8! b imm))
    ((x64-imm32? imm)
     (x64-rex b 1 0 0 dst)
     (nbuf-u8! b #x81)
     (x64-modrm-reg b ext dst)
     (nbuf-u32! b imm))
    (else
     (x64-mov-imm64 b X64-SCR imm)
     (x64-alu-rr b (+ (arithmetic-shift ext 3) 1) dst X64-SCR))))

(define (x64-add-rr b dst src) (x64-alu-rr b #x01 dst src))
(define (x64-or-rr  b dst src) (x64-alu-rr b #x09 dst src))
(define (x64-and-rr b dst src) (x64-alu-rr b #x21 dst src))
(define (x64-sub-rr b dst src) (x64-alu-rr b #x29 dst src))
(define (x64-xor-rr b dst src) (x64-alu-rr b #x31 dst src))
(define (x64-cmp-rr b lhs rhs) (x64-alu-rr b #x39 lhs rhs))

(define (x64-add-imm b dst imm) (if (not (= imm 0)) (x64-alu-ri b 0 dst imm)))
(define (x64-or-imm  b dst imm) (x64-alu-ri b 1 dst imm))
(define (x64-and-imm b dst imm) (x64-alu-ri b 4 dst imm))
(define (x64-sub-imm b dst imm) (if (not (= imm 0)) (x64-alu-ri b 5 dst imm)))
(define (x64-xor-imm b dst imm) (x64-alu-ri b 6 dst imm))
(define (x64-cmp-imm b lhs imm) (x64-alu-ri b 7 lhs imm))

;; Flags-preserving signed offset into any dst (uses LEA when disp32 fits).
(define (x64-add-offset b dst base off)
  (cond
    ((= off 0)
     (x64-mov b dst base))
    ((x64-imm32? off)
     (x64-lea-mem b dst base off))
    (else
     (if (= dst base)
         (begin
           (x64-mov-imm64 b X64-SCR off)
           (x64-add-rr b dst X64-SCR))
         (begin
           (x64-mov-imm64 b dst off)
           (x64-add-rr b dst base))))))

(define (x64-test-rr b lhs rhs)
  (x64-rex b 1 rhs 0 lhs)
  (nbuf-u8! b #x85)
  (x64-modrm-reg b rhs lhs))

(define (x64-test-imm b lhs imm)
  (if (x64-imm32? imm)
      (begin
        (x64-rex b 1 0 0 lhs)
        (nbuf-u8! b #xf7)
        (x64-modrm-reg b 0 lhs)
        (nbuf-u32! b imm))
      (begin
        (x64-mov-imm64 b X64-SCR imm)
        (x64-test-rr b lhs X64-SCR))))

(define (x64-neg b dst)
  (x64-rex b 1 0 0 dst)
  (nbuf-u8! b #xf7)
  (x64-modrm-reg b 3 dst))

(define (x64-not b dst)
  (x64-rex b 1 0 0 dst)
  (nbuf-u8! b #xf7)
  (x64-modrm-reg b 2 dst))

;; Signed 64x64->64 multiply: dst = dst * src (sets OF=CF=1 on signed 64-bit overflow)
(define (x64-imul-rr b dst src)
  (x64-rex b 1 dst 0 src)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b #xaf)
  (x64-modrm-reg b dst src))

;; Sign-extend RAX into RDX:RAX and divide by rm64 (quotient->RAX, remainder->RDX)
(define (x64-cqo b)
  (nbuf-u8! b #x48)
  (nbuf-u8! b #x99))

(define (x64-idiv b rm)
  (x64-rex b 1 0 0 rm)
  (nbuf-u8! b #xf7)
  (x64-modrm-reg b 7 rm))

(define (x64-idiv-mem b base disp)
  (x64-rex b 1 0 0 base)
  (nbuf-u8! b #xf7)
  (x64-modrm-mem b 7 base disp))

;; Shifts by immediate (0..63) and by CL
(define (x64-shift-imm b ext dst cnt)
  (if (> cnt 0)
      (begin
        (x64-rex b 1 0 0 dst)
        (if (= cnt 1)
            (begin
              (nbuf-u8! b #xd1)
              (x64-modrm-reg b ext dst))
            (begin
              (nbuf-u8! b #xc1)
              (x64-modrm-reg b ext dst)
              (nbuf-u8! b (bitwise-and cnt 63)))))))

(define (x64-shl-imm b dst cnt) (x64-shift-imm b 4 dst cnt))
(define (x64-shr-imm b dst cnt) (x64-shift-imm b 5 dst cnt))
(define (x64-sar-imm b dst cnt) (x64-shift-imm b 7 dst cnt))

(define (x64-shift-cl b ext dst)
  (x64-rex b 1 0 0 dst)
  (nbuf-u8! b #xd3)
  (x64-modrm-reg b ext dst))

(define (x64-shl-cl b dst) (x64-shift-cl b 4 dst))
(define (x64-shr-cl b dst) (x64-shift-cl b 5 dst))
(define (x64-sar-cl b dst) (x64-shift-cl b 7 dst))

;; CMOVcc r64, r64 (dst = src if cond)
(define (x64-cmov b cc dst src)
  (x64-rex b 1 dst 0 src)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b (+ #x40 (bitwise-and cc 15)))
  (x64-modrm-reg b dst src))

(define (x64-pause b)
  (nbuf-u8! b #xf3)
  (nbuf-u8! b #x90))

;; --- Memory Loads, Stores, LEA ---

(define (x64-lea-mem b dst base disp)
  (if (x64-imm32? disp)
      (begin
        (x64-rex b 1 dst 0 base)
        (nbuf-u8! b #x8d)
        (x64-modrm-mem b dst base disp))
      (begin
        (x64-mov-imm64 b X64-SCR disp)
        (x64-add-rr b X64-SCR base)
        (x64-mov b dst X64-SCR))))

(define (x64-load64 b dst base disp)
  (if (x64-imm32? disp)
      (begin
        (x64-rex b 1 dst 0 base)
        (nbuf-u8! b #x8b)
        (x64-modrm-mem b dst base disp))
      (begin
        (x64-mov-imm64 b X64-SCR disp)
        (x64-add-rr b X64-SCR base)
        (x64-rex b 1 dst 0 X64-SCR)
        (nbuf-u8! b #x8b)
        (x64-modrm-mem b dst X64-SCR 0))))

(define (x64-store64 b base disp src)
  (if (x64-imm32? disp)
      (begin
        (x64-rex b 1 src 0 base)
        (nbuf-u8! b #x89)
        (x64-modrm-mem b src base disp))
      (begin
        (x64-mov-imm64 b X64-SCR disp)
        (x64-add-rr b X64-SCR base)
        (x64-rex b 1 src 0 X64-SCR)
        (nbuf-u8! b #x89)
        (x64-modrm-mem b src X64-SCR 0))))

;; 32-bit unsigned load (zero-extends to 64-bit) & store
(define (x64-load32z b dst base disp)
  (if (x64-imm32? disp)
      (begin
        (x64-rex b 0 dst 0 base)
        (nbuf-u8! b #x8b)
        (x64-modrm-mem b dst base disp))
      (begin
        (x64-mov-imm64 b X64-SCR disp)
        (x64-add-rr b X64-SCR base)
        (x64-rex b 0 dst 0 X64-SCR)
        (nbuf-u8! b #x8b)
        (x64-modrm-mem b dst X64-SCR 0))))

(define (x64-store32 b base disp src)
  (if (x64-imm32? disp)
      (begin
        (x64-rex b 0 src 0 base)
        (nbuf-u8! b #x89)
        (x64-modrm-mem b src base disp))
      (begin
        (x64-mov-imm64 b X64-SCR disp)
        (x64-add-rr b X64-SCR base)
        (x64-rex b 0 src 0 X64-SCR)
        (nbuf-u8! b #x89)
        (x64-modrm-mem b src X64-SCR 0))))

;; 8-bit / 16-bit / 32-bit unsigned loads & stores at [base + index*scale + disp]
(define (x64-load8z-sib b dst base idx scale-lg disp)
  (x64-rex b 0 dst idx base)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b #xb6)
  (x64-modrm-sib b dst base idx scale-lg disp))

(define (x64-load16z-sib b dst base idx scale-lg disp)
  (x64-rex b 0 dst idx base)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b #xb7)
  (x64-modrm-sib b dst base idx scale-lg disp))

(define (x64-load32z-sib b dst base idx scale-lg disp)
  (x64-rex b 0 dst idx base)
  (nbuf-u8! b #x8b)
  (x64-modrm-sib b dst base idx scale-lg disp))

(define (x64-store8-sib b base idx scale-lg disp src)
  ;; Force REX when src is 4..7 (spl/bpl/sil/dil) so low byte is encoded cleanly.
  (x64-rex b 0 src idx base (and (>= src 4) (<= src 7)))
  (nbuf-u8! b #x88)
  (x64-modrm-sib b src base idx scale-lg disp))

(define (x64-store16-sib b base idx scale-lg disp src)
  (nbuf-u8! b #x66)
  (x64-rex b 0 src idx base)
  (nbuf-u8! b #x89)
  (x64-modrm-sib b src base idx scale-lg disp))

(define (x64-store32-sib b base idx scale-lg disp src)
  (x64-rex b 0 src idx base)
  (nbuf-u8! b #x89)
  (x64-modrm-sib b src base idx scale-lg disp))

(define (x64-store64-sib b base idx scale-lg disp src)
  (x64-rex b 1 src idx base)
  (nbuf-u8! b #x89)
  (x64-modrm-sib b src base idx scale-lg disp))

(define (x64-store8-mem b base disp src)
  (x64-rex b 0 src 0 base (and (>= src 4) (<= src 7)))
  (nbuf-u8! b #x88)
  (x64-modrm-mem b src base disp))

(define (x64-store16-mem b base disp src)
  (nbuf-u8! b #x66)
  (x64-rex b 0 src 0 base)
  (nbuf-u8! b #x89)
  (x64-modrm-mem b src base disp))

;; --- Relocated Symbol Addressing (shared ELF64 & Mach-O64 reloc kinds) ---

;; Local symbol address: lea dst, [rip + sym]
(define (x64-lea-sym b dst sym-name)
  (x64-rex b 1 dst 0 0)
  (nbuf-u8! b #x8d)
  (nbuf-u8! b (bitwise-ior (arithmetic-shift (bitwise-and dst 7) 3) 5))
  (let ((off (nbuf-len b)))
    (nbuf-reloc! b off 'x64-pc32 sym-name 0)
    (nbuf-u32! b 0)))

;; Load 64-bit value from local symbol: mov dst, [rip + sym]
(define (x64-load-sym b dst sym-name)
  (x64-rex b 1 dst 0 0)
  (nbuf-u8! b #x8b)
  (nbuf-u8! b (bitwise-ior (arithmetic-shift (bitwise-and dst 7) 3) 5))
  (let ((off (nbuf-len b)))
    (nbuf-reloc! b off 'x64-pc32 sym-name 0)
    (nbuf-u32! b 0)))

;; Load address of external symbol via GOT: mov dst, [rip + sym@GOTPCREL]
(define (x64-got-load b dst sym-name)
  (x64-rex b 1 dst 0 0)
  (nbuf-u8! b #x8b)
  (nbuf-u8! b (bitwise-ior (arithmetic-shift (bitwise-and dst 7) 3) 5))
  (let ((off (nbuf-len b)))
    (nbuf-reloc! b off 'x64-gotpcrel sym-name 0)
    (nbuf-u32! b 0)))

;; --- Control Flow ---

(define (x64-jmp b lbl)
  (nbuf-u8! b #xe9)
  (let ((off (nbuf-len b)))
    (nbuf-fixup! b off 'rel32 lbl)
    (nbuf-u32! b 0)))

(define (x64-jcc b cc lbl)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b (+ #x80 (bitwise-and cc 15)))
  (let ((off (nbuf-len b)))
    (nbuf-fixup! b off 'rel32 lbl)
    (nbuf-u32! b 0)))

(define (x64-jmp-sym b sym-name)
  (nbuf-u8! b #xe9)
  (let ((off (nbuf-len b)))
    (nbuf-reloc! b off 'x64-branch32 sym-name 0)
    (nbuf-u32! b 0)))

(define (x64-call-sym b sym-name)
  (nbuf-u8! b #xe8)
  (let ((off (nbuf-len b)))
    (nbuf-reloc! b off 'x64-branch32 sym-name 0)
    (nbuf-u32! b 0)))

(define (x64-jmp-reg b reg)
  (x64-rex b 0 0 0 reg)
  (nbuf-u8! b #xff)
  (x64-modrm-reg b 4 reg))

(define (x64-ret b)
  (nbuf-u8! b #xc3))

;; --- Resolve Local PC-Relative Branch Fixups ---

(define (x64-resolve-fixups! b)
  (let ((labels (nbuf-labels b)))
    (for-each
      (lambda (fx)
        (let* ((off   (car fx))
               (kind  (cadr fx))
               (lbl   (caddr fx))
               (t-off (table-ref labels lbl #f)))
          (if (not t-off)
              (error "x64-resolve-fixups!: undefined label" lbl))
          (case kind
            ((rel32)
             (let ((disp (- t-off (+ off 4))))
               (if (not (x64-imm32? disp))
                   (error "x64-resolve-fixups!: rel32 out of range" lbl disp))
               (nbuf-put-u32! b off disp)))
            (else
             (error "x64-resolve-fixups!: unknown fixup kind" kind)))))
      (nbuf-fixups b))))

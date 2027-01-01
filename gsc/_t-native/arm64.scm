;;;============================================================================
;;; File: "_t-native/arm64.scm"
;;; Minimal, self-contained AArch64 instruction encoder for Gambit native .o.
;;;============================================================================

;; Physical AArch64 registers
;; Gambit preserve_none host ABI (verified bit-exact on Clang 21 & GCC 16):
;;   arg0 (ps) = x20, arg1 (pc) = x21, arg2 (fp) = x22, arg3 (r0) = x23,
;;   arg4 (r1) = x24, arg5 (r2) = x25, arg6 (r3) = x26, arg7 (r4) = x27,
;;   arg8 (hp) = x28.
;; Note: x20..x28 are all AAPCS64 C callee-saved registers, so cold C helper
;; calls (bl _helper) preserve all 9 GVM registers with zero spills/reloads.

(define A64-X0   0)
(define A64-X1   1)
(define A64-X2   2)
(define A64-X3   3)
(define A64-X4   4)
(define A64-X5   5)
(define A64-X6   6)
(define A64-X7   7)
(define A64-X8   8)
(define A64-X9   9)
(define A64-X10 10)
(define A64-X11 11)
(define A64-X12 12)
(define A64-X13 13)
(define A64-X14 14)
(define A64-X15 15)
(define A64-X16 16)
(define A64-X17 17)
(define A64-X19 19)
(define A64-PS  20)
(define A64-PC  21)
(define A64-FP  22)
(define A64-R0  23)
(define A64-R1  24)
(define A64-R2  25)
(define A64-R3  26)
(define A64-R4  27)
(define A64-HP  28)
(define A64-X29 29)
(define A64-LR  30)
(define A64-SP  31)
(define A64-XZR 31)

;; Condition codes
(define A64-EQ  0)
(define A64-NE  1)
(define A64-CS  2) ;; unsigned >= (HS)
(define A64-CC  3) ;; unsigned <  (LO)
(define A64-MI  4)
(define A64-PL  5)
(define A64-VS  6)
(define A64-VC  7)
(define A64-HI  8) ;; unsigned >
(define A64-LS  9) ;; unsigned <=
(define A64-GE 10) ;; signed >=
(define A64-LT 11) ;; signed <
(define A64-GT 12) ;; signed >
(define A64-LE 13) ;; signed <=

(define (a64-emit b insn) (nbuf-u32! b insn))

(define (a64-mask bits v)
  (bitwise-and v (- (arithmetic-shift 1 bits) 1)))

(define (a64-bits v shift)
  (arithmetic-shift v shift))

;; --- Moves & Immediates ---

(define (a64-movz b rd imm16 #!optional (hw 0))
  (a64-emit b (bitwise-ior #xd2800000
                           (a64-bits (a64-mask 2 hw) 21)
                           (a64-bits (a64-mask 16 imm16) 5)
                           (a64-mask 5 rd))))

(define (a64-movn b rd imm16 #!optional (hw 0))
  (a64-emit b (bitwise-ior #x92800000
                           (a64-bits (a64-mask 2 hw) 21)
                           (a64-bits (a64-mask 16 imm16) 5)
                           (a64-mask 5 rd))))

(define (a64-movk b rd imm16 hw)
  (a64-emit b (bitwise-ior #xf2800000
                           (a64-bits (a64-mask 2 hw) 21)
                           (a64-bits (a64-mask 16 imm16) 5)
                           (a64-mask 5 rd))))

;; ORR Xd, XZR, Xm  (register-to-register mov; does not touch SP)
(define (a64-mov b rd rm)
  (if (not (= rd rm))
      (a64-emit b (bitwise-ior #xaa0003e0
                               (a64-bits (a64-mask 5 rm) 16)
                               (a64-mask 5 rd)))))

;; ADD Xd, Xn, #0  (SP-safe move)
(define (a64-mov-sp b rd rn)
  (a64-emit b (bitwise-ior #x91000000
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

;; Materialize any signed/unsigned 64-bit integer into rd in 1..4 instructions.
(define (a64-mov-imm64 b rd val)
  (let* ((u  (bitwise-and val #xffffffffffffffff))
         (c0 (bitwise-and u #xffff))
         (c1 (bitwise-and (arithmetic-shift u -16) #xffff))
         (c2 (bitwise-and (arithmetic-shift u -32) #xffff))
         (c3 (bitwise-and (arithmetic-shift u -48) #xffff))
         (zeros (+ (if (= c0 0) 1 0) (if (= c1 0) 1 0)
                   (if (= c2 0) 1 0) (if (= c3 0) 1 0)))
         (ones  (+ (if (= c0 #xffff) 1 0) (if (= c1 #xffff) 1 0)
                   (if (= c2 #xffff) 1 0) (if (= c3 #xffff) 1 0))))
    (cond
      ((= zeros 4)
       (a64-movz b rd 0 0))
      ((> ones zeros)
       ;; Use MOVN for the first non-#xffff chunk, then MOVK for remaining.
       (let ((chunks (vector c0 c1 c2 c3))
             (started? #f))
         (let loop ((hw 0))
           (if (< hw 4)
               (let ((c (vector-ref chunks hw)))
                 (if (not (= c #xffff))
                     (if (not started?)
                         (begin
                           (a64-movn b rd (bitwise-xor c #xffff) hw)
                           (set! started? #t))
                         (a64-movk b rd c hw)))
                 (loop (+ hw 1)))))
         (if (not started?)
             (a64-movn b rd 0 0))))
      (else
       (let ((chunks (vector c0 c1 c2 c3))
             (started? #f))
         (let loop ((hw 0))
           (if (< hw 4)
               (let ((c (vector-ref chunks hw)))
                 (if (not (= c 0))
                     (if (not started?)
                         (begin
                           (a64-movz b rd c hw)
                           (set! started? #t))
                         (a64-movk b rd c hw)))
                 (loop (+ hw 1))))))))))

;; --- Integer ALU ---

(define (a64-add-imm b rd rn imm12 #!optional (shift12? #f))
  (a64-emit b (bitwise-ior #x91000000
                           (if shift12? #x00400000 0)
                           (a64-bits (a64-mask 12 imm12) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-adds-imm b rd rn imm12 #!optional (shift12? #f))
  (a64-emit b (bitwise-ior #xb1000000
                           (if shift12? #x00400000 0)
                           (a64-bits (a64-mask 12 imm12) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-sub-imm b rd rn imm12 #!optional (shift12? #f))
  (a64-emit b (bitwise-ior #xd1000000
                           (if shift12? #x00400000 0)
                           (a64-bits (a64-mask 12 imm12) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-subs-imm b rd rn imm12 #!optional (shift12? #f))
  (a64-emit b (bitwise-ior #xf1000000
                           (if shift12? #x00400000 0)
                           (a64-bits (a64-mask 12 imm12) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

;; Signed offset add/sub helper (handles negative or large offsets cleanly).
(define (a64-add-offset b rd rn off scratch)
  (cond
    ((= off 0)
     (if (not (= rd rn)) (a64-mov b rd rn)))
    ((and (> off 0) (< off 4096))
     (a64-add-imm b rd rn off))
    ((and (< off 0) (> off -4096))
     (a64-sub-imm b rd rn (- off)))
    ((and (> off 0) (< off (* 4096 4096)) (= (bitwise-and off 4095) 0))
     (a64-add-imm b rd rn (arithmetic-shift off -12) #t))
    ((and (< off 0) (> off (- (* 4096 4096))) (= (bitwise-and (- off) 4095) 0))
     (a64-sub-imm b rd rn (arithmetic-shift (- off) -12) #t))
    (else
     (a64-mov-imm64 b scratch off)
     (a64-add-reg b rd rn scratch))))

(define (a64-cmp-imm b rn imm12)
  (if (>= imm12 0)
      (a64-subs-imm b A64-XZR rn imm12)
      (a64-adds-imm b A64-XZR rn (- imm12))))

(define (a64-add-reg b rd rn rm)
  (a64-emit b (bitwise-ior #x8b000000
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-adds-reg b rd rn rm)
  (a64-emit b (bitwise-ior #xab000000
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-sub-reg b rd rn rm)
  (a64-emit b (bitwise-ior #xcb000000
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-subs-reg b rd rn rm)
  (a64-emit b (bitwise-ior #xeb000000
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-cmp-reg b rn rm)
  (a64-subs-reg b A64-XZR rn rm))

(define (a64-neg b rd rm)
  (a64-sub-reg b rd A64-XZR rm))

(define (a64-mul b rd rn rm)
  (a64-emit b (bitwise-ior #x9b007c00
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-sdiv b rd rn rm)
  (a64-emit b (bitwise-ior #x9ac00c00
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

;; MSUB Xd, Xn, Xm, Xa  (Xd = Xa - Xn * Xm; used for signed remainder)
(define (a64-msub b rd rn rm ra)
  (a64-emit b (bitwise-ior #x9b008000
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 ra) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

;; 32-bit unsigned scaled load/store and release store (for int/u32 struct fields)
(define (a64-ldr-w-imm b rt rn uimm)
  (a64-emit b (bitwise-ior #xb9400000
                           (a64-bits (a64-mask 12 (arithmetic-shift uimm -2)) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-ldr-w-off b rt rn off scratch)
  (if (and (>= off 0) (< off 16384) (= (bitwise-and off 3) 0))
      (a64-ldr-w-imm b rt rn off)
      (begin
        (a64-add-offset b scratch rn off scratch)
        (a64-ldr-w-imm b rt scratch 0))))

(define (a64-stlr-w b rt rn)
  (a64-emit b (bitwise-ior #x889ffc00
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-and-reg b rd rn rm)
  (a64-emit b (bitwise-ior #x8a000000
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-ands-reg b rd rn rm)
  (a64-emit b (bitwise-ior #xea000000
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-tst-reg b rn rm)
  (a64-ands-reg b A64-XZR rn rm))

(define (a64-orr-reg b rd rn rm)
  (a64-emit b (bitwise-ior #xaa000000
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-eor-reg b rd rn rm)
  (a64-emit b (bitwise-ior #xca000000
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-mvn b rd rm)
  (a64-emit b (bitwise-ior #xaa2003e0
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-mask 5 rd))))

;; AND/ANDS with low-k-bits mask ((1<<k)-1), e.g., k=3 -> mask #x7, k=8 -> #xff
(define (a64-and-lowbits b rd rn k)
  (a64-emit b (bitwise-ior #x92400000
                           (a64-bits (- k 1) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-tst-lowbits b rn k)
  (a64-emit b (bitwise-ior #xf2400000
                           (a64-bits (- k 1) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           A64-XZR)))

;; Shifts by immediate (64-bit)
(define (a64-lsl-imm b rd rn shift)
  (let ((immr (modulo (- 64 shift) 64))
        (imms (- 63 shift)))
    (a64-emit b (bitwise-ior #xd3400000
                             (a64-bits immr 16)
                             (a64-bits imms 10)
                             (a64-bits (a64-mask 5 rn) 5)
                             (a64-mask 5 rd)))))

(define (a64-lsr-imm b rd rn shift)
  (a64-emit b (bitwise-ior #xd340fc00
                           (a64-bits (a64-mask 6 shift) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-asr-imm b rd rn shift)
  (a64-emit b (bitwise-ior #x9340fc00
                           (a64-bits (a64-mask 6 shift) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-lslv b rd rn rm)
  (a64-emit b (bitwise-ior #x9ac02000
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-lsrv b rd rn rm)
  (a64-emit b (bitwise-ior #x9ac02400
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

(define (a64-asrv b rd rn rm)
  (a64-emit b (bitwise-ior #x9ac02800
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

;; CSEL Xd, Xn, Xm, cond
(define (a64-csel b rd rn rm cond)
  (a64-emit b (bitwise-ior #x9a800000
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 4 cond) 12)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rd))))

;; --- Memory Load / Store ---

;; Unsigned scaled 64-bit load/store: [rn, #uimm] (uimm multiple of 8, 0..32760)
(define (a64-ldr-imm b rt rn uimm)
  (a64-emit b (bitwise-ior #xf9400000
                           (a64-bits (a64-mask 12 (arithmetic-shift uimm -3)) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-str-imm b rt rn uimm)
  (a64-emit b (bitwise-ior #xf9000000
                           (a64-bits (a64-mask 12 (arithmetic-shift uimm -3)) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

;; Signed unscaled 64-bit load/store: [rn, #simm9] (-256..255)
(define (a64-ldur b rt rn simm9)
  (a64-emit b (bitwise-ior #xf8400000
                           (a64-bits (a64-mask 9 simm9) 12)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-stur b rt rn simm9)
  (a64-emit b (bitwise-ior #xf8000000
                           (a64-bits (a64-mask 9 simm9) 12)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

;; General signed-offset 64-bit load/store (picks scaled, unscaled, or scratch).
(define (a64-ldr-off b rt rn off scratch)
  (cond
    ((and (>= off 0) (< off 32768) (= (bitwise-and off 7) 0))
     (a64-ldr-imm b rt rn off))
    ((and (>= off -256) (<= off 255))
     (a64-ldur b rt rn off))
    (else
     (a64-add-offset b scratch rn off scratch)
     (a64-ldr-imm b rt scratch 0))))

(define (a64-str-off b rt rn off scratch)
  (cond
    ((and (>= off 0) (< off 32768) (= (bitwise-and off 7) 0))
     (a64-str-imm b rt rn off))
    ((and (>= off -256) (<= off 255))
     (a64-stur b rt rn off))
    (else
     (a64-add-offset b scratch rn off scratch)
     (a64-str-imm b rt scratch 0))))

;; Indexed 64-bit load/store: [rn, rm] (byte offset in rm)
(define (a64-ldr-reg b rt rn rm)
  (a64-emit b (bitwise-ior #xf8606800
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-str-reg b rt rn rm)
  (a64-emit b (bitwise-ior #xf8206800
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

;; Byte/word load/store (unsigned)
(define (a64-ldrb-reg b rt rn rm)
  (a64-emit b (bitwise-ior #x38606800
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-strb-reg b rt rn rm)
  (a64-emit b (bitwise-ior #x38206800
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

;; Pair pre/post indexed (for C-ABI call frames saving x29, x30)
(define (a64-stp-pre b rt1 rt2 rn simm7-bytes)
  (a64-emit b (bitwise-ior #xa9800000
                           (a64-bits (a64-mask 7 (arithmetic-shift simm7-bytes -3)) 15)
                           (a64-bits (a64-mask 5 rt2) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt1))))

(define (a64-ldp-post b rt1 rt2 rn simm7-bytes)
  (a64-emit b (bitwise-ior #xa8c00000
                           (a64-bits (a64-mask 7 (arithmetic-shift simm7-bytes -3)) 15)
                           (a64-bits (a64-mask 5 rt2) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt1))))

;; Acquire load / Release store (64-bit) for SMP SATB write barriers
(define (a64-ldar b rt rn)
  (a64-emit b (bitwise-ior #xc8dffc00
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-stlr b rt rn)
  (a64-emit b (bitwise-ior #xc89ffc00
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

;; --- Relocated Symbol Addressing (shared Mach-O64 & ELF64 reloc kinds) ---

;; Local symbol address: ADRP rd, sym + ADD rd, rd, sym@PAGEOFF
(define (a64-adrp-add b rd sym-name)
  (let ((off1 (nbuf-len b)))
    (nbuf-reloc! b off1 'page21 sym-name 0)
    (a64-emit b (bitwise-ior #x90000000 (a64-mask 5 rd))))
  (let ((off2 (nbuf-len b)))
    (nbuf-reloc! b off2 'pageoff12 sym-name 0)
    (a64-add-imm b rd rd 0)))

;; Load 64-bit value from local symbol: ADRP rd, sym + LDR rd, [rd, sym@PAGEOFF]
(define (a64-adrp-ldr b rd sym-name)
  (let ((off1 (nbuf-len b)))
    (nbuf-reloc! b off1 'page21 sym-name 0)
    (a64-emit b (bitwise-ior #x90000000 (a64-mask 5 rd))))
  (let ((off2 (nbuf-len b)))
    (nbuf-reloc! b off2 'pageoff12 sym-name 0)
    (a64-ldr-imm b rd rd 0)))

;; Load address of external symbol via GOT: ADRP rd, sym@GOTPAGE + LDR rd, [rd, sym@GOTPAGEOFF]
(define (a64-got-load b rd sym-name)
  (let ((off1 (nbuf-len b)))
    (nbuf-reloc! b off1 'got-page21 sym-name 0)
    (a64-emit b (bitwise-ior #x90000000 (a64-mask 5 rd))))
  (let ((off2 (nbuf-len b)))
    (nbuf-reloc! b off2 'got-pageoff12 sym-name 0)
    (a64-ldr-imm b rd rd 0)))

;; --- Control Flow (Local labels + External/Local Symbol Branches) ---

(define (a64-b b lbl)
  (let ((off (nbuf-len b)))
    (nbuf-fixup! b off 'b26 lbl)
    (a64-emit b #x14000000)))

(define (a64-bl b lbl)
  (let ((off (nbuf-len b)))
    (nbuf-fixup! b off 'b26 lbl)
    (a64-emit b #x94000000)))

(define (a64-b-sym b sym-name)
  (let ((off (nbuf-len b)))
    (nbuf-reloc! b off 'branch26 sym-name 0)
    (a64-emit b #x14000000)))

(define (a64-bl-sym b sym-name)
  (let ((off (nbuf-len b)))
    (nbuf-reloc! b off 'branch26 sym-name 0)
    (a64-emit b #x94000000)))

(define (a64-b-cond b cond lbl)
  (let ((off (nbuf-len b)))
    (nbuf-fixup! b off 'b19 lbl)
    (a64-emit b (bitwise-ior #x54000000 (a64-mask 4 cond)))))

(define (a64-cbz b rt lbl)
  (let ((off (nbuf-len b)))
    (nbuf-fixup! b off 'b19 lbl)
    (a64-emit b (bitwise-ior #xb4000000 (a64-mask 5 rt)))))

(define (a64-cbnz b rt lbl)
  (let ((off (nbuf-len b)))
    (nbuf-fixup! b off 'b19 lbl)
    (a64-emit b (bitwise-ior #xb5000000 (a64-mask 5 rt)))))

(define (a64-tbz b rt bit lbl)
  (let ((off (nbuf-len b))
        (b5  (arithmetic-shift bit -5))
        (b40 (bitwise-and bit 31)))
    (nbuf-fixup! b off 'b14 lbl)
    (a64-emit b (bitwise-ior #x36000000
                             (a64-bits b5 31)
                             (a64-bits b40 19)
                             (a64-mask 5 rt)))))

(define (a64-tbnz b rt bit lbl)
  (let ((off (nbuf-len b))
        (b5  (arithmetic-shift bit -5))
        (b40 (bitwise-and bit 31)))
    (nbuf-fixup! b off 'b14 lbl)
    (a64-emit b (bitwise-ior #x37000000
                             (a64-bits b5 31)
                             (a64-bits b40 19)
                             (a64-mask 5 rt)))))

(define (a64-br b rn)
  (a64-emit b (bitwise-ior #xd61f0000 (a64-bits (a64-mask 5 rn) 5))))

(define (a64-blr b rn)
  (a64-emit b (bitwise-ior #xd63f0000 (a64-bits (a64-mask 5 rn) 5))))

(define (a64-ret b)
  (a64-emit b #xd65f03c0))

;; --- Resolve Local PC-Relative Branch Fixups ---

(define (a64-resolve-fixups! b)
  (let ((labels (nbuf-labels b)))
    (for-each
      (lambda (fx)
        (let* ((off   (car fx))
               (kind  (cadr fx))
               (lbl   (caddr fx))
               (t-off (table-ref labels lbl #f)))
          (if (not t-off)
              (error "a64-resolve-fixups!: undefined label" lbl))
          (let ((disp (arithmetic-shift (- t-off off) -2))
                (insn (nbuf-get-u32 b off)))
            (case kind
              ((b26)
               (if (or (< disp -33554432) (> disp 33554431))
                   (error "a64-resolve-fixups!: b26 out of range" lbl disp))
               (nbuf-put-u32! b off (bitwise-ior insn (a64-mask 26 disp))))
              ((b19)
               (if (or (< disp -262144) (> disp 262143))
                   (error "a64-resolve-fixups!: b19 out of range" lbl disp))
               (nbuf-put-u32! b off (bitwise-ior insn (a64-bits (a64-mask 19 disp) 5))))
              ((b14)
               (if (or (< disp -8192) (> disp 8191))
                   (error "a64-resolve-fixups!: b14 out of range" lbl disp))
               (nbuf-put-u32! b off (bitwise-ior insn (a64-bits (a64-mask 14 disp) 5))))
              (else
               (error "a64-resolve-fixups!: unknown fixup kind" kind))))))
      (nbuf-fixups b))))

;;;============================================================================
;;; File: "_t-native/arm64-mem.scm"
;;; ARM64 (AArch64) memory loads/stores, SP frame ops, SMP atomics,
;;; CPU relax hints, and Mach-O64 / ELF64 relocated symbol addressing.
;;;============================================================================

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

;; SP-safe stack frame adjustment & spill-slot load/store (rn=31 means SP here).
(define (a64-sub-sp-imm b bytes)
  (cond
    ((= bytes 0) #f)
    ((< bytes 4096) (a64-sub-imm b A64-SP A64-SP bytes))
    (else
     (let ((hi (arithmetic-shift bytes -12))
           (lo (bitwise-and bytes 4095)))
       (if (> hi 0) (a64-sub-imm b A64-SP A64-SP hi #t))
       (if (> lo 0) (a64-sub-imm b A64-SP A64-SP lo))))))

(define (a64-add-sp-imm b bytes)
  (cond
    ((= bytes 0) #f)
    ((< bytes 4096) (a64-add-imm b A64-SP A64-SP bytes))
    (else
     (let ((hi (arithmetic-shift bytes -12))
           (lo (bitwise-and bytes 4095)))
       (if (> hi 0) (a64-add-imm b A64-SP A64-SP hi #t))
       (if (> lo 0) (a64-add-imm b A64-SP A64-SP lo))))))

(define (a64-ldr-sp-off b rt off scratch)
  (if (and (>= off 0) (< off 32768) (= (bitwise-and off 7) 0))
      (a64-ldr-imm b rt A64-SP off)
      (begin
        (a64-mov-sp b scratch A64-SP)
        (a64-add-offset b scratch scratch off scratch)
        (a64-ldr-imm b rt scratch 0))))

(define (a64-str-sp-off b rt off scratch)
  (if (and (>= off 0) (< off 32768) (= (bitwise-and off 7) 0))
      (a64-str-imm b rt A64-SP off)
      (begin
        (a64-mov-sp b scratch A64-SP)
        (a64-add-offset b scratch scratch off scratch)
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

;; Byte / halfword / 32-bit word load/store (unsigned, indexed & scaled imm)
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

(define (a64-ldrh-reg b rt rn rm)
  (a64-emit b (bitwise-ior #x78606800
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-strh-reg b rt rn rm)
  (a64-emit b (bitwise-ior #x78206800
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-ldr-w-reg b rt rn rm)
  (a64-emit b (bitwise-ior #xb8606800
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-str-w-reg b rt rn rm)
  (a64-emit b (bitwise-ior #xb8206800
                           (a64-bits (a64-mask 5 rm) 16)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-strb-imm b rt rn uimm)
  (a64-emit b (bitwise-ior #x39000000
                           (a64-bits (a64-mask 12 uimm) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-strh-imm b rt rn uimm)
  (a64-emit b (bitwise-ior #x79000000
                           (a64-bits (a64-mask 12 (arithmetic-shift uimm -1)) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-str-w-imm b rt rn uimm)
  (a64-emit b (bitwise-ior #xb9000000
                           (a64-bits (a64-mask 12 (arithmetic-shift uimm -2)) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

;; Pair pre/post indexed (for C-ABI call frames saving x29, x30, w0..w4)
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

;; Acquire load / Release store (64-bit) & spin-wait relax hints for SMP
(define (a64-ldar b rt rn)
  (a64-emit b (bitwise-ior #xc8dffc00
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-stlr b rt rn)
  (a64-emit b (bitwise-ior #xc89ffc00
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 rt))))

(define (a64-isb b)
  (a64-emit b #xd5033fdf))

(define (a64-yield b)
  (a64-emit b #xd503203f))

;; --- Relocated Symbol Addressing (shared Mach-O64 & ELF64 reloc kinds) ---

;; Local symbol address: ADRP rd, sym + ADD rd, rd, sym@PAGEOFF
(define (a64-adrp-add b rd sym-name)
  (let ((off1 (nbuf-len b)))
    (nbuf-reloc! b off1 'page21 sym-name 0)
    (a64-emit b (bitwise-ior #x90000000 (a64-mask 5 rd))))
  (let ((off2 (nbuf-len b)))
    (nbuf-reloc! b off2 'pageoff12-add sym-name 0)
    (a64-add-imm b rd rd 0)))

;; Load 64-bit value from local symbol: ADRP rd, sym + LDR rd, [rd, sym@PAGEOFF]
(define (a64-adrp-ldr b rd sym-name)
  (let ((off1 (nbuf-len b)))
    (nbuf-reloc! b off1 'page21 sym-name 0)
    (a64-emit b (bitwise-ior #x90000000 (a64-mask 5 rd))))
  (let ((off2 (nbuf-len b)))
    (nbuf-reloc! b off2 'pageoff12-ldr64 sym-name 0)
    (a64-ldr-imm b rd rd 0)))

;; Load address of external symbol via GOT: ADRP rd, sym@GOTPAGE + LDR rd, [rd, sym@GOTPAGEOFF]
(define (a64-got-load b rd sym-name)
  (let ((off1 (nbuf-len b)))
    (nbuf-reloc! b off1 'got-page21 sym-name 0)
    (a64-emit b (bitwise-ior #x90000000 (a64-mask 5 rd))))
  (let ((off2 (nbuf-len b)))
    (nbuf-reloc! b off2 'got-pageoff12 sym-name 0)
    (a64-ldr-imm b rd rd 0)))

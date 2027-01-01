;;;============================================================================
;;; File: "_t-native/arm64-fp.scm"
;;; AArch64 double-precision floating-point (f64) instruction encoders.
;;;============================================================================

(define (a64-ldr-d-imm b dt rn uimm)
  (a64-emit b (bitwise-ior #xfd400000
                           (a64-bits (a64-mask 12 (arithmetic-shift uimm -3)) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 dt))))

(define (a64-str-d-imm b dt rn uimm)
  (a64-emit b (bitwise-ior #xfd000000
                           (a64-bits (a64-mask 12 (arithmetic-shift uimm -3)) 10)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 dt))))

(define (a64-ldur-d b dt rn simm9)
  (a64-emit b (bitwise-ior #xfc400000
                           (a64-bits (a64-mask 9 simm9) 12)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 dt))))

(define (a64-stur-d b dt rn simm9)
  (a64-emit b (bitwise-ior #xfc000000
                           (a64-bits (a64-mask 9 simm9) 12)
                           (a64-bits (a64-mask 5 rn) 5)
                           (a64-mask 5 dt))))

(define (a64-fadd-d b dd dn dm)
  (a64-emit b (bitwise-ior #x1e602800
                           (a64-bits (a64-mask 5 dm) 16)
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 dd))))

(define (a64-fsub-d b dd dn dm)
  (a64-emit b (bitwise-ior #x1e603800
                           (a64-bits (a64-mask 5 dm) 16)
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 dd))))

(define (a64-fmul-d b dd dn dm)
  (a64-emit b (bitwise-ior #x1e600800
                           (a64-bits (a64-mask 5 dm) 16)
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 dd))))

(define (a64-fdiv-d b dd dn dm)
  (a64-emit b (bitwise-ior #x1e601800
                           (a64-bits (a64-mask 5 dm) 16)
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 dd))))

(define (a64-fneg-d b dd dn)
  (a64-emit b (bitwise-ior #x1e614000
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 dd))))

(define (a64-fabs-d b dd dn)
  (a64-emit b (bitwise-ior #x1e60c000
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 dd))))

(define (a64-fsqrt-d b dd dn)
  (a64-emit b (bitwise-ior #x1e61c000
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 dd))))

(define (a64-fcmp-d b dn dm)
  (a64-emit b (bitwise-ior #x1e602000
                           (a64-bits (a64-mask 5 dm) 16)
                           (a64-bits (a64-mask 5 dn) 5))))

(define (a64-scvtf-d b dd xn)
  (a64-emit b (bitwise-ior #x9e620000
                           (a64-bits (a64-mask 5 xn) 5)
                           (a64-mask 5 dd))))

(define (a64-fcvtzs-d b xd dn)
  (a64-emit b (bitwise-ior #x9e780000
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 xd))))

(define (a64-fmov-d-x b dd xn)
  (a64-emit b (bitwise-ior #x9e670000
                           (a64-bits (a64-mask 5 xn) 5)
                           (a64-mask 5 dd))))

(define (a64-fmov-x-d b xd dn)
  (a64-emit b (bitwise-ior #x9e660000
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 xd))))

;; FMOV Dd, Dn (register-to-register double move)
(define (a64-fmov-d b dd dn)
  (if (not (= dd dn))
      (a64-emit b (bitwise-ior #x1e604000
                               (a64-bits (a64-mask 5 dn) 5)
                               (a64-mask 5 dd)))))

;; Rounding instructions (IEEE-754 single-instruction floor/ceil/trunc)
(define (a64-frintm-d b dd dn)
  (a64-emit b (bitwise-ior #x1e654000
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 dd))))

(define (a64-frintp-d b dd dn)
  (a64-emit b (bitwise-ior #x1e64c000
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 dd))))

(define (a64-frintz-d b dd dn)
  (a64-emit b (bitwise-ior #x1e65c000
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 dd))))

;; FCMP Dn, #0.0
(define (a64-fcmp-zero-d b dn)
  (a64-emit b (bitwise-ior #x1e602008
                           (a64-bits (a64-mask 5 dn) 5))))

;; FCSEL Dd, Dn, Dm, cond
(define (a64-fcsel-d b dd dn dm cond)
  (a64-emit b (bitwise-ior #x1e600c00
                           (a64-bits (a64-mask 5 dm) 16)
                           (a64-bits (a64-mask 4 cond) 12)
                           (a64-bits (a64-mask 5 dn) 5)
                           (a64-mask 5 dd))))

;; SP-safe double spill-slot load/store
(define (a64-ldr-d-sp-off b dt off scratch)
  (if (and (>= off 0) (< off 32768) (= (bitwise-and off 7) 0))
      (a64-ldr-d-imm b dt A64-SP off)
      (begin
        (a64-mov-sp b scratch A64-SP)
        (a64-add-offset b scratch scratch off scratch)
        (a64-ldr-d-imm b dt scratch 0))))

(define (a64-str-d-sp-off b dt off scratch)
  (if (and (>= off 0) (< off 32768) (= (bitwise-and off 7) 0))
      (a64-str-d-imm b dt A64-SP off)
      (begin
        (a64-mov-sp b scratch A64-SP)
        (a64-add-offset b scratch scratch off scratch)
        (a64-str-d-imm b dt scratch 0))))

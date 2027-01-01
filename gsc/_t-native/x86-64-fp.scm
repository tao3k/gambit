;;;============================================================================
;;; File: "_t-native/x86-64-fp.scm"
;;; Baseline x86-64 SSE2 scalar double-precision (f64) instruction encoders.
;;; Uses only mandatory x86-64 SSE2 instructions (zero SSE4.1/AVX requirement).
;;;============================================================================

;; Helper: F2 [REX] 0F <op> ModR/M(dst, src)
(define (x64-sd-rr b op dst src)
  (nbuf-u8! b #xf2)
  (x64-rex b 0 dst 0 src)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b op)
  (x64-modrm-reg b dst src))

;; MOVSD xmm_dst, xmm_src
(define (x64-movsd-rr b dst src)
  (if (not (= dst src))
      (x64-sd-rr b #x10 dst src)))

;; MOVSD xmm_dst, [base + disp]
(define (x64-load-sd b dst base disp)
  (if (x64-imm32? disp)
      (begin
        (nbuf-u8! b #xf2)
        (x64-rex b 0 dst 0 base)
        (nbuf-u8! b #x0f)
        (nbuf-u8! b #x10)
        (x64-modrm-mem b dst base disp))
      (begin
        (x64-check-scr! base 'x64-load-sd)
        (x64-mov-imm64 b X64-SCR disp)
        (x64-add-rr b X64-SCR base)
        (nbuf-u8! b #xf2)
        (x64-rex b 0 dst 0 X64-SCR)
        (nbuf-u8! b #x0f)
        (nbuf-u8! b #x10)
        (x64-modrm-mem b dst X64-SCR 0))))

;; MOVSD [base + disp], xmm_src
(define (x64-store-sd b base disp src)
  (if (x64-imm32? disp)
      (begin
        (nbuf-u8! b #xf2)
        (x64-rex b 0 src 0 base)
        (nbuf-u8! b #x0f)
        (nbuf-u8! b #x11)
        (x64-modrm-mem b src base disp))
      (begin
        (x64-check-scr! base 'x64-store-sd)
        (x64-mov-imm64 b X64-SCR disp)
        (x64-add-rr b X64-SCR base)
        (nbuf-u8! b #xf2)
        (x64-rex b 0 src 0 X64-SCR)
        (nbuf-u8! b #x0f)
        (nbuf-u8! b #x11)
        (x64-modrm-mem b src X64-SCR 0))))

;; MOVSD xmm_dst, [base + idx*8 + disp]
(define (x64-load-sd-sib b dst base idx scale-lg disp)
  (nbuf-u8! b #xf2)
  (x64-rex b 0 dst idx base)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b #x10)
  (x64-modrm-sib b dst base idx scale-lg disp))

;; MOVSD [base + idx*8 + disp], xmm_src
(define (x64-store-sd-sib b base idx scale-lg disp src)
  (nbuf-u8! b #xf2)
  (x64-rex b 0 src idx base)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b #x11)
  (x64-modrm-sib b src base idx scale-lg disp))

;; Arithmetic: dst = dst <op> src
(define (x64-addsd b dst src)  (x64-sd-rr b #x58 dst src))
(define (x64-mulsd b dst src)  (x64-sd-rr b #x59 dst src))
(define (x64-subsd b dst src)  (x64-sd-rr b #x5c dst src))
(define (x64-divsd b dst src)  (x64-sd-rr b #x5e dst src))
(define (x64-sqrtsd b dst src) (x64-sd-rr b #x51 dst src))

;; UCOMISD xmm1, xmm2 (66 [REX] 0F 2E ModR/M(xmm1, xmm2))
;; Sets ZF, PF, CF:
;;   Unordered (NaN): ZF=1, PF=1, CF=1
;;   xmm1 > xmm2:     ZF=0, PF=0, CF=0 (A)
;;   xmm1 < xmm2:     ZF=0, PF=0, CF=1 (B)
;;   xmm1 == xmm2:    ZF=1, PF=0, CF=0 (E & NP)
(define (x64-ucomisd b lhs rhs)
  (nbuf-u8! b #x66)
  (x64-rex b 0 lhs 0 rhs)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b #x2e)
  (x64-modrm-reg b lhs rhs))

;; XORPD xmm_dst, xmm_src (66 [REX] 0F 57) - used for fast 0.0 zeroing
(define (x64-xorpd b dst src)
  (nbuf-u8! b #x66)
  (x64-rex b 0 dst 0 src)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b #x57)
  (x64-modrm-reg b dst src))

;; CVTSI2SD xmm_dst, r64 (F2 REX.W 0F 2A)
(define (x64-cvtsi2sd b xdst gsrc)
  (nbuf-u8! b #xf2)
  (x64-rex b 1 xdst 0 gsrc)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b #x2a)
  (x64-modrm-reg b xdst gsrc))

;; CVTTSD2SI r64, xmm_src (F2 REX.W 0F 2C) - truncating toward zero
(define (x64-cvttsd2si b gdst xsrc)
  (nbuf-u8! b #xf2)
  (x64-rex b 1 gdst 0 xsrc)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b #x2c)
  (x64-modrm-reg b gdst xsrc))

;; MOVQ xmm_dst, r64 (66 REX.W 0F 6E)
(define (x64-movq-x-g b xdst gsrc)
  (nbuf-u8! b #x66)
  (x64-rex b 1 xdst 0 gsrc)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b #x6e)
  (x64-modrm-reg b xdst gsrc))

;; MOVQ r64, xmm_src (66 REX.W 0F 7E)
(define (x64-movq-g-x b gdst xsrc)
  (nbuf-u8! b #x66)
  (x64-rex b 1 xsrc 0 gdst)
  (nbuf-u8! b #x0f)
  (nbuf-u8! b #x7e)
  (x64-modrm-reg b xsrc gdst))

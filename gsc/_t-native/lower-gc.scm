;;;============================================================================
;;; File: "_t-native/lower-gc.scm"
;;; ARM64 inline generational + SATB write-barrier emission matching
;;; ___GC_STORE_SLOT and ___SET_GLO in include/_gambit/mem.h.in.
;;;============================================================================

;; Save/restore caller-saved w0..w4 (x13..x17) around AAPCS64 C runtime calls.
;; x20..x28 (ps..hp), x19 (___temp), and d8..d15 (F64V1..F64V8) are callee-saved
;; in AAPCS64; x13..x17 are caller-saved and may remain live across statements.
(define (nlow-save-w-regs! t)
  (a64-stp-pre t A64-X13 A64-X14 A64-SP -16)
  (a64-stp-pre t A64-X15 A64-X16 A64-SP -16)
  (a64-stp-pre t A64-X17 A64-X19 A64-SP -16))

(define (nlow-restore-w-regs! t)
  (a64-ldp-post t A64-X17 A64-X19 A64-SP 16)
  (a64-ldp-post t A64-X15 A64-X16 A64-SP 16)
  (a64-ldp-post t A64-X13 A64-X14 A64-SP 16))

;; Call a Gambit runtime GC barrier helper (static: direct BL; dynamic: indirect
;; via ___local_gstate->fn so .o1 bundles have zero unresolved Gambit symbols
;; even when loaded into statically linked hosts). x16/x17 are caller-saved
;; scratch already preserved by nlow-save-w-regs!.
(define (nlow-call-gc-helper! c sym gs-off)
  (let ((t (nctx-text c)))
    (if (nctx-dynamic? c)
        (begin
          (a64-adrp-ldr t A64-X16 "___local_gstate")
          (a64-ldr-off t A64-X16 A64-X16 gs-off A64-X17)
          (a64-blr t A64-X16))
        (a64-bl-sym t sym))))

;; Emit inline production ___GENERATIONAL_GC=1 write barrier for a heap slot.
;; Precondition: obj-reg = x7 (owner Scheme object), slot-reg = x8 (&slot),
;;               val-reg = x9 (value to store). Clobbers x0..x3, x10..x12.
(define (nlow-emit-gc-store-slot! c obj-reg slot-reg val-reg)
  (let ((t   (nctx-text c))
        (abi (nctx-abi c)))
    (if (not (nabi-gen-gc? abi))
        (a64-str-imm t val-reg slot-reg 0)
        (let ((lbl-imm      (gensym 'wb_imm))
              (lbl-slow-ptr (gensym 'wb_slow_ptr))
              (lbl-slow-imm (gensym 'wb_slow_imm))
              (lbl-rel      (gensym 'wb_rel))
              (lbl-done     (gensym 'wb_done)))
          (a64-ldr-imm t A64-X11 A64-PS (nabi-ps-wb-fast-base abi))
          ;; Immediate vs memory-allocated pointer check (verified by nabi-mem-alloc-bit-ok?)
          (a64-tbz t val-reg 0 lbl-imm)
          ;; Pointer value fast path: check if slot lies inside local nursery
          (a64-eor-reg t A64-X12 slot-reg A64-X11)
          (a64-ldr-imm t A64-X10 A64-PS (nabi-ps-wb-fast-mask abi))
          (a64-tst-reg t A64-X12 A64-X10)
          (a64-b-cond t A64-NE lbl-slow-ptr)
          (a64-tbnz t A64-X11 0 lbl-rel)
          (a64-str-imm t val-reg slot-reg 0)
          (a64-b t lbl-done)
          ;; Cold pointer trap: ___gc_store_barrier_trap(ps, obj, slot_ptr, val)
          (nbuf-label! t lbl-slow-ptr)
          (a64-stp-pre t A64-X29 A64-LR A64-SP -16)
          (a64-mov-sp  t A64-X29 A64-SP)
          (nlow-save-w-regs! t)
          (a64-stp-pre t slot-reg val-reg A64-SP -16)
          (a64-mov t A64-X10 obj-reg)
          (a64-mov t A64-X11 slot-reg)
          (a64-mov t A64-X12 val-reg)
          (a64-mov t A64-X0 A64-PS)
          (a64-mov t A64-X1 A64-X10)
          (a64-mov t A64-X2 A64-X11)
          (a64-mov t A64-X3 A64-X12)
          (nlow-call-gc-helper! c "___gc_store_barrier_trap" (nabi-gs-store-barrier-trap abi))
          (a64-ldp-post t slot-reg val-reg A64-SP 16)
          (nlow-restore-w-regs! t)
          (a64-ldp-post t A64-X29 A64-LR A64-SP 16)
          (a64-ldr-imm t A64-X11 A64-PS (nabi-ps-wb-fast-base abi))
          (a64-tbnz t A64-X11 0 lbl-rel)
          (a64-str-imm t val-reg slot-reg 0)
          (a64-b t lbl-done)
          (nbuf-label! t lbl-rel)
          (a64-stlr t val-reg slot-reg)
          (a64-b t lbl-done)
          ;; Immediate value fast path
          (nbuf-label! t lbl-imm)
          (a64-cmp-imm t A64-X11 1)
          (a64-b-cond t A64-LS lbl-slow-imm)
          (a64-str-imm t val-reg slot-reg 0)
          (a64-b t lbl-done)
          ;; Cold imm SATB trap: ___gc_satb_imm_trap(ps, slot_ptr)
          (nbuf-label! t lbl-slow-imm)
          (a64-stp-pre t A64-X29 A64-LR A64-SP -16)
          (a64-mov-sp  t A64-X29 A64-SP)
          (nlow-save-w-regs! t)
          (a64-stp-pre t slot-reg val-reg A64-SP -16)
          (a64-mov t A64-X11 slot-reg)
          (a64-mov t A64-X0 A64-PS)
          (a64-mov t A64-X1 A64-X11)
          (nlow-call-gc-helper! c "___gc_satb_imm_trap" (nabi-gs-satb-imm-trap abi))
          (a64-ldp-post t slot-reg val-reg A64-SP 16)
          (nlow-restore-w-regs! t)
          (a64-ldp-post t A64-X29 A64-LR A64-SP 16)
          (a64-str-imm t val-reg slot-reg 0)
          (nbuf-label! t lbl-done)))))

;; Emit inline production ___GENERATIONAL_GC=1 write barrier for global store.
;; Precondition: slot-reg = x8 (&___G_foo.val), val-reg = x9 (value).
;; Clobbers x0..x1, x10..x12.
(define (nlow-emit-set-glo! c slot-reg val-reg)
  (let ((t   (nctx-text c))
        (abi (nctx-abi c)))
    (if (not (nabi-gen-gc? abi))
        (a64-str-imm t val-reg slot-reg 0)
        (let ((lbl-satb-done (gensym 'glo_satb_done))
              (lbl-satb-pop  (gensym 'glo_satb_pop))
              (lbl-imm       (gensym 'glo_imm))
              (lbl-esc-mark  (gensym 'glo_esc_mark))
              (lbl-esc-done  (gensym 'glo_esc_done))
              (lbl-rel       (gensym 'glo_rel))
              (lbl-done      (gensym 'glo_done)))
          ;; 1. SATB + Zero-GC enclave trap check:
          ;;    Delegate old-slot deletion and zero_gc_region_active_ escape
          ;;    gating to ___gc_satb_imm_trap(ps, slot_ptr), which traps even
          ;;    when *slot holds an immediate (#f, 0, #!void).
          (a64-ldr-w-off t A64-X11 A64-PS (nabi-ps-satb-active abi) A64-X12)
          (a64-cbz t A64-X11 lbl-satb-done)
          (a64-stp-pre t A64-X29 A64-LR A64-SP -16)
          (a64-mov-sp  t A64-X29 A64-SP)
          (nlow-save-w-regs! t)
          (a64-stp-pre t slot-reg val-reg A64-SP -16)
          (a64-mov t A64-X1 slot-reg)
          (a64-mov t A64-X0 A64-PS)
          (nlow-call-gc-helper! c "___gc_satb_imm_trap" (nabi-gs-satb-imm-trap abi))
          (a64-ldp-post t slot-reg val-reg A64-SP 16)
          (a64-ldr-w-off t A64-X11 A64-PS (nabi-ps-satb-active abi) A64-X12)
          (a64-cmp-imm t A64-X11 1)
          (a64-b-cond t A64-LE lbl-satb-pop)
          (a64-tbz t val-reg 0 lbl-satb-pop)
          (a64-stp-pre t slot-reg val-reg A64-SP -16)
          (a64-mov t A64-X1 val-reg)
          (a64-mov t A64-X0 A64-PS)
          (nlow-call-gc-helper! c "___gc_satb_barrier_val" (nabi-gs-satb-barrier-val abi))
          (a64-ldp-post t slot-reg val-reg A64-SP 16)
          (nbuf-label! t lbl-satb-pop)
          (nlow-restore-w-regs! t)
          (a64-ldp-post t A64-X29 A64-LR A64-SP 16)
          (nbuf-label! t lbl-satb-done)
          ;; 2. Generational young-escape check
          (a64-tbz t val-reg 0 lbl-imm)
          ;; Header word of val: *(WORD*)(val & ~((1 << TB) - 1))
          (a64-mov-imm64 t A64-X12 (nabi-tag-clear-mask abi))
          (a64-and-reg t A64-X10 val-reg A64-X12)
          (a64-ldr-imm t A64-X10 A64-X10 0)
          (a64-and-lowbits t A64-X10 A64-X10 (nabi-htb abi))
          (if (= (nabi-movable0 abi) 0)
              (a64-cbz t A64-X10 lbl-esc-mark)
              (begin
                (a64-cmp-imm t A64-X10 (nabi-movable0 abi))
                (a64-b-cond t A64-EQ lbl-esc-mark)))
          (a64-cmp-imm t A64-X10 (nabi-still abi))
          (a64-b-cond t A64-NE lbl-esc-done)
          (nbuf-label! t lbl-esc-mark)
          (a64-movz t A64-X11 1 0)
          (a64-str-off t A64-X11 A64-PS (nabi-ps-young-escaped abi) A64-X12)
          (a64-add-offset t A64-X12 A64-PS (nabi-ps-glo-overflow abi) A64-X12)
          (a64-stlr-w t A64-X11 A64-X12)
          (nbuf-label! t lbl-esc-done)
          (a64-ldr-imm t A64-X11 A64-PS (nabi-ps-wb-fast-base abi))
          (a64-tbnz t A64-X11 0 lbl-rel)
          (a64-str-imm t val-reg slot-reg 0)
          (a64-b t lbl-done)
          (nbuf-label! t lbl-rel)
          (a64-stlr t val-reg slot-reg)
          (a64-b t lbl-done)
          (nbuf-label! t lbl-imm)
          (a64-str-imm t val-reg slot-reg 0)
          (nbuf-label! t lbl-done)))))

;; Store src-reg to a global cell while preserving all live caller integer
;; scratch x0..(tmp-2) and live caller FP scratch d0..(dt-1) across both
;; inline barrier scratch regs and cold SATB C helper calls.
;; Zero stack overhead in the common statement-level case (tmp <= 1, dt == 0).
(define (nlow-emit-set-glo-preserving! c glo-c-id src-reg tmp)
  (let* ((t        (nctx-text c))
         (abi      (nctx-abi c))
         (live-int (max 0 (- tmp 1)))
         (live-f64 (nctx-dtmp-lo c))
         (xpairs   (quotient (+ live-int 1) 2))
         (fbytes   (bitwise-and (+ (* live-f64 8) 15) (bitwise-not 15))))
    (let lp ((i 0))
      (if (< i xpairs)
          (begin
            (a64-stp-pre t (* i 2) (+ (* i 2) 1) A64-SP -16)
            (lp (+ i 1)))))
    (if (> fbytes 0)
        (begin
          (a64-sub-sp-imm t fbytes)
          (let lp ((i 0))
            (if (< i live-f64)
                (begin
                  (a64-str-d-imm t i A64-SP (* i 8))
                  (lp (+ i 1)))))))
    (a64-mov t A64-X9 src-reg)
    (nlow-load-glo-struct! c A64-X8 glo-c-id)
    (a64-add-imm t A64-X8 A64-X8 (nabi-glo-val abi))
    (nlow-emit-set-glo! c A64-X8 A64-X9)
    (if (> fbytes 0)
        (begin
          (let lp ((i 0))
            (if (< i live-f64)
                (begin
                  (a64-ldr-d-imm t i A64-SP (* i 8))
                  (lp (+ i 1)))))
          (a64-add-sp-imm t fbytes)))
    (let lp ((i (- xpairs 1)))
      (if (>= i 0)
          (begin
            (a64-ldp-post t (* i 2) (+ (* i 2) 1) A64-SP 16)
            (lp (- i 1)))))))

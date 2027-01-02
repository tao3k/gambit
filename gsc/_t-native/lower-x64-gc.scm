;;;============================================================================
;;; File: "_t-native/lower-x64-gc.scm"
;;; x86-64 C-ABI cold helper calls (preserving caller-saved preserve_none GVM
;;; regs R1..R4/HP + live scratch), inline generational/SATB write barriers,
;;; and SysV AMD64 module entry routines (___setup_mod, ___init_mod, ___LNK_*).
;;;============================================================================

;; Save the 5 caller-saved preserve_none GVM regs (rdi=R1, rsi=R2, rdx=R3,
;; rcx=R4, r8=HP) plus the 4 scratch GPRs (rax, r9, r10, r11) into a 72-byte
;; stack frame. Since rsp % 16 == 8 inside any preserve_none procedure body
;; (frame-bytes is always a multiple of 16), sub rsp, 72 aligns rsp % 16 == 0
;; exactly as required by SysV AMD64 before `call`.
;; Note: r12(PS), r13(PC), r14(FP), r15(R0), rbx(SCR), rbp are callee-saved
;; in SysV AMD64 and survive C calls untouched.
(define X64-CSAVE-BYTES 72)

(define (x64-save-c-regs! t)
  (x64-sub-imm t X64-RSP X64-CSAVE-BYTES)
  (x64-store64 t X64-RSP 0  X64-R1)  ;; rdi
  (x64-store64 t X64-RSP 8  X64-R2)  ;; rsi
  (x64-store64 t X64-RSP 16 X64-R3)  ;; rdx
  (x64-store64 t X64-RSP 24 X64-R4)  ;; rcx
  (x64-store64 t X64-RSP 32 X64-HP)  ;; r8
  (x64-store64 t X64-RSP 40 X64-RAX)
  (x64-store64 t X64-RSP 48 X64-R9)
  (x64-store64 t X64-RSP 56 X64-R10)
  (x64-store64 t X64-RSP 64 X64-R11))

(define (x64-restore-c-regs! t)
  (x64-load64 t X64-R1  X64-RSP 0)
  (x64-load64 t X64-R2  X64-RSP 8)
  (x64-load64 t X64-R3  X64-RSP 16)
  (x64-load64 t X64-R4  X64-RSP 24)
  (x64-load64 t X64-HP  X64-RSP 32)
  (x64-load64 t X64-RAX X64-RSP 40)
  (x64-load64 t X64-R9  X64-RSP 48)
  (x64-load64 t X64-R10 X64-RSP 56)
  (x64-load64 t X64-R11 X64-RSP 64)
  (x64-add-imm t X64-RSP X64-CSAVE-BYTES))

;; Call a Gambit runtime GC barrier helper (static: direct CALL; dynamic: indirect
;; via ___local_gstate->fn so .o1 bundles have zero unresolved Gambit symbols
;; even in statically linked hosts). X64-RAX is already saved by x64-save-c-regs!.
(define (x64-call-gc-helper! c sym gs-off)
  (let ((t (nctx-text c)))
    (if (nctx-dynamic? c)
        (begin
          (x64-load-sym t X64-RAX "___local_gstate")
          (x64-load64 t X64-RAX X64-RAX gs-off)
          (x64-call-reg t X64-RAX))
        (x64-call-sym t sym))))

;; Emit inline production ___GENERATIONAL_GC=1 write barrier for a heap slot.
;; Precondition: obj-reg = X64-RAX, slot-reg = X64-R9, val-reg = X64-R10.
;; Clobbers X64-R11 and X64-SCR; preserves all 9 GVM regs.
;; Note: x86-64 TSO guarantees store-release and load-acquire natively on plain
;; aligned 64-bit MOV instructions, so no explicit release fence is needed.
(define (x64-emit-gc-store-slot! c obj-reg slot-reg val-reg)
  (let ((t   (nctx-text c))
        (abi (nctx-abi c)))
    (if (not (nabi-gen-gc? abi))
        (x64-store64 t slot-reg 0 val-reg)
        (let ((lbl-imm      (gensym 'xwb_imm))
              (lbl-slow-ptr (gensym 'xwb_slow_ptr))
              (lbl-slow-imm (gensym 'xwb_slow_imm))
              (lbl-done     (gensym 'xwb_done)))
          (x64-load64 t X64-R11 X64-PS (nabi-ps-wb-fast-base abi))
          ;; Immediate vs memory-allocated pointer check (bit 0 == 1)
          (x64-test-imm t val-reg 1)
          (x64-jcc t X64-E lbl-imm)
          ;; Pointer fast path: ((slot ^ wb_fast_base) & wb_fast_mask) == 0
          (x64-mov t X64-SCR slot-reg)
          (x64-xor-rr t X64-SCR X64-R11)
          (x64-load64 t X64-R11 X64-PS (nabi-ps-wb-fast-mask abi))
          (x64-test-rr t X64-SCR X64-R11)
          (x64-jcc t X64-NE lbl-slow-ptr)
          (x64-store64 t slot-reg 0 val-reg)
          (x64-jmp t lbl-done)
          ;; Cold pointer trap: ___gc_store_barrier_trap(ps, obj, slot_ptr, val)
          (nbuf-label! t lbl-slow-ptr)
          (x64-save-c-regs! t)
          ;; Reload obj/slot/val from saved slots (r10=val, r9=slot, rax=obj)
          ;; into SysV arg regs: rdi=ps, rsi=obj, rdx=slot, rcx=val.
          (x64-mov t X64-RDI X64-PS)
          (x64-mov t X64-RSI obj-reg)
          (x64-mov t X64-RDX slot-reg)
          (x64-mov t X64-RCX val-reg)
          (x64-call-gc-helper! c "___gc_store_barrier_trap" (nabi-gs-store-barrier-trap abi))
          (x64-restore-c-regs! t)
          (x64-store64 t slot-reg 0 val-reg)
          (x64-jmp t lbl-done)
          ;; Immediate fast path: wb_fast_base <= 1 triggers SATB trap
          (nbuf-label! t lbl-imm)
          (x64-cmp-imm t X64-R11 1)
          (x64-jcc t X64-BE lbl-slow-imm)
          (x64-store64 t slot-reg 0 val-reg)
          (x64-jmp t lbl-done)
          ;; Cold imm SATB trap: ___gc_satb_imm_trap(ps, slot_ptr)
          (nbuf-label! t lbl-slow-imm)
          (x64-save-c-regs! t)
          (x64-mov t X64-RDI X64-PS)
          (x64-mov t X64-RSI slot-reg)
          (x64-call-gc-helper! c "___gc_satb_imm_trap" (nabi-gs-satb-imm-trap abi))
          (x64-restore-c-regs! t)
          (x64-store64 t slot-reg 0 val-reg)
          (nbuf-label! t lbl-done)))))

;; Emit inline production ___GENERATIONAL_GC=1 write barrier for global store.
;; Precondition: slot-reg = X64-R9 (&___G_foo.val), val-reg = X64-R10 (value).
;; Clobbers X64-R11 and X64-SCR; preserves X64-RAX, X64-R9, X64-R10, and all 9 GVM regs.
(define (x64-emit-set-glo! c slot-reg val-reg)
  (let ((t   (nctx-text c))
        (abi (nctx-abi c)))
    (if (not (nabi-gen-gc? abi))
        (x64-store64 t slot-reg 0 val-reg)
        (let ((lbl-satb-done (gensym 'xglo_satb_done))
              (lbl-satb-pop  (gensym 'xglo_satb_pop))
              (lbl-imm       (gensym 'xglo_imm))
              (lbl-esc-mark  (gensym 'xglo_esc_mark))
              (lbl-esc-done  (gensym 'xglo_esc_done))
              (lbl-done      (gensym 'xglo_done)))
          ;; 1. SATB + Zero-GC enclave trap check (32-bit int field):
          ;;    Delegate old-slot deletion and zero_gc_region_active_ escape
          ;;    gating to ___gc_satb_imm_trap(ps, slot_ptr).
          (x64-load32z t X64-R11 X64-PS (nabi-ps-satb-active abi))
          (x64-test-rr t X64-R11 X64-R11)
          (x64-jcc t X64-E lbl-satb-done)
          (x64-save-c-regs! t)
          (x64-mov t X64-RSI slot-reg)
          (x64-mov t X64-RDI X64-PS)
          (x64-call-gc-helper! c "___gc_satb_imm_trap" (nabi-gs-satb-imm-trap abi))
          (x64-load32z t X64-R11 X64-PS (nabi-ps-satb-active abi))
          (x64-cmp-imm t X64-R11 1)
          (x64-jcc t X64-LE lbl-satb-pop)
          ;; Reload original val-reg from saved frame (offset 56 = X64-R10)
          (x64-load64 t X64-RAX X64-RSP 56)
          (x64-test-imm t X64-RAX 1)
          (x64-jcc t X64-E lbl-satb-pop)
          (x64-mov t X64-RDI X64-PS)
          (x64-mov t X64-RSI X64-RAX)
          (x64-call-gc-helper! c "___gc_satb_barrier_val" (nabi-gs-satb-barrier-val abi))
          (nbuf-label! t lbl-satb-pop)
          (x64-restore-c-regs! t)
          (nbuf-label! t lbl-satb-done)
          ;; 2. Generational young-escape check (uses X64-SCR so X64-RAX stays live!)
          (x64-test-imm t val-reg 1)
          (x64-jcc t X64-E lbl-imm)
          (x64-mov t X64-SCR val-reg)
          (x64-and-imm t X64-SCR (nabi-tag-clear-mask abi))
          (x64-load64 t X64-SCR X64-SCR 0)
          (x64-and-imm t X64-SCR (- (arithmetic-shift 1 (nabi-htb abi)) 1))
          (if (= (nabi-movable0 abi) 0)
              (begin
                (x64-test-rr t X64-SCR X64-SCR)
                (x64-jcc t X64-E lbl-esc-mark))
              (begin
                (x64-cmp-imm t X64-SCR (nabi-movable0 abi))
                (x64-jcc t X64-E lbl-esc-mark)))
          (x64-cmp-imm t X64-SCR (nabi-still abi))
          (x64-jcc t X64-NE lbl-esc-done)
          (nbuf-label! t lbl-esc-mark)
          (x64-mov-imm64 t X64-R11 1)
          (x64-store64 t X64-PS (nabi-ps-young-escaped abi) X64-R11)
          (x64-store32 t X64-PS (nabi-ps-glo-overflow abi) X64-R11)
          (nbuf-label! t lbl-esc-done)
          (x64-store64 t slot-reg 0 val-reg)
          (x64-jmp t lbl-done)
          (nbuf-label! t lbl-imm)
          (x64-store64 t slot-reg 0 val-reg)
          (nbuf-label! t lbl-done)))))

;; Store src-reg to a global cell while preserving live X64-RAX (depth >= 1),
;; live X64-R9 (depth >= 2), and live xmm0..(dt-1) across cold SATB C calls.
(define (x64-emit-set-glo-preserving! c glo-c-id src-reg depth)
  (let* ((t        (nctx-text c))
         (abi      (nctx-abi c))
         (save-r9? (>= depth 2))
         (live-f64 (nctx-dtmp-lo c))
         (fbytes   (bitwise-and (+ (* live-f64 8) 15) (bitwise-not 15))))
    (x64-mov t X64-R10 src-reg)
    (if save-r9?
        (x64-store64 t X64-RSP (x64-spill-off c depth) X64-R9))
    (if (> fbytes 0)
        (begin
          (x64-sub-imm t X64-RSP fbytes)
          (let lp ((i 0))
            (if (< i live-f64)
                (begin
                  (x64-store-sd t X64-RSP (* i 8) i)
                  (lp (+ i 1)))))))
    (x64-load-glo-struct! c X64-R9 glo-c-id)
    (x64-add-offset t X64-R9 X64-R9 (nabi-glo-val abi))
    (x64-emit-set-glo! c X64-R9 X64-R10)
    (if (> fbytes 0)
        (begin
          (let lp ((i 0))
            (if (< i live-f64)
                (begin
                  (x64-load-sd t i X64-RSP (* i 8))
                  (lp (+ i 1)))))
          (x64-add-imm t X64-RSP fbytes)))
    (if save-r9?
        (x64-load64 t X64-R9 X64-RSP (x64-spill-off c depth)))))

;; Emit SysV AMD64 C-ABI module entry/init routines (___setup_mod, ___init_mod,
;; ___LNK_<mod>) into nobj-text. Called from module-meta.scm when arch == 'x86-64.
(define (nmeta-emit-x64-entry-procs! o abi linker-sym syms keys mod-prms mod-glos
                                     #!optional (dynamic? #f))
  (let ((text     (nobj-text o))
        (ws       (nabi-ws abi))
        (lbl-size (nabi-sizeof-lbl abi)))
    ;; 1. ___setup_mod
    (x64-align-nop! text 16)
    (nobj-def-sym! o "___setup_mod" 'text (nbuf-len text) #f)
    (if (not (null? mod-prms))
        (begin
          (x64-load-sym text X64-R10 "___lp")
          (if dynamic? (x64-lea-sym text X64-HP "___glotbl"))
          (for-each
            (lambda (mp)
              (let ((glo-ref (car mp))
                    (lbl-idx (cadr mp)))
                (x64-add-offset text X64-R9 X64-R10 (* lbl-idx lbl-size))
                (if dynamic?
                    (x64-load64 text X64-R11 X64-HP (* glo-ref ws))
                    (x64-got-load text X64-R11 glo-ref))
                (x64-store64 text X64-R11 (nabi-glo-prm abi) X64-R9)))
            mod-prms)))
    (x64-mov-imm64 text X64-RAX 0)
    (x64-ret text)

    ;; 2. ___init_mod
    (x64-align-nop! text 16)
    (nobj-def-sym! o "___init_mod" 'text (nbuf-len text) #f)
    (if (not (null? mod-glos))
        (begin
          (x64-load-sym text X64-R10 "___lp")
          (if dynamic? (x64-lea-sym text X64-HP "___glotbl"))
          (for-each
            (lambda (mg)
              (let ((glo-ref (car mg))
                    (lbl-idx (cadr mg)))
                (x64-add-offset text X64-R9 X64-R10 (* lbl-idx lbl-size))
                (if dynamic?
                    (x64-load64 text X64-R11 X64-HP (* glo-ref ws))
                    (x64-got-load text X64-R11 glo-ref))
                (x64-store64 text X64-R11 (nabi-glo-val abi) X64-R9)))
            mod-glos)))
    (x64-mov-imm64 text X64-RAX 0)
    (x64-ret text)

    ;; 3. Exported ___LNK_<mod>
    (x64-align-nop! text 16)
    (nobj-def-sym! o linker-sym 'text (nbuf-len text) #t)
    (if dynamic?
        (begin
          (x64-lea-sym text X64-RAX "___local_gstate")
          (x64-store64 text X64-RAX 0 X64-RDI)))
    (if (and (not dynamic?) (not (null? syms)))
        (begin
          (x64-lea-sym text X64-R10 "___symtbl")
          (for-each
            (lambda (s)
              (let ((idx  (car s))
                    (csym (cadr s)))
                (x64-got-load text X64-R9 csym)
                (x64-store64 text X64-R10 (* idx ws) X64-R9)))
            syms)))
    (if (and (not dynamic?) (not (null? keys)))
        (begin
          (x64-lea-sym text X64-R10 "___keytbl")
          (for-each
            (lambda (k)
              (let ((idx  (car k))
                    (ckey (cadr k)))
                (x64-got-load text X64-R9 ckey)
                (x64-store64 text X64-R10 (* idx ws) X64-R9)))
            keys)))
    (x64-lea-sym text X64-RAX "___module_descr")
    (x64-ret text)))

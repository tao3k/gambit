(define (make-cgc-riscv arch)
  (let ((cgc (make-codegen-context)))
    (codegen-context-listing-format-set! cgc 'gnu)
    (asm-init-code-block cgc 0 'le)
    (riscv-arch-set! cgc arch)
    cgc))

;;------------------------------------------------------------------------------
;;--------------------------- RISC-V 32-bit backend ----------------------------
;;------------------------------------------------------------------------------

(define (riscv-32-target)
  (cpu-make-target
    'riscv-32 '((".c" . RISCV-32))
    (make-backend make-cgc-riscv-32 (riscv-32-info) (riscv-instructions) (riscv-routines)))) ; XXX

(define (make-cgc-riscv-32)
  (make-cgc-riscv 'RV32I))

(define (riscv-32-info)
  (riscv-info 'RV32I 4 3))

;;------------------------------------------------------------------------------
;;--------------------------- RISC-V 64-bit backend ----------------------------
;;------------------------------------------------------------------------------

(define (riscv-64-target)
  (cpu-make-target
    'riscv-64 '((".c" . RISCV-64))
    (make-backend make-cgc-riscv-64 (riscv-64-info) (riscv-instructions) (riscv-routines)))) ; XXX

(define (make-cgc-riscv-64)
  (make-cgc-riscv 'RV64I))

(define (riscv-64-info)
  (riscv-info 'RV64I 8 2))

;;------------------------------------------------------------------------------

;; RISC-V backend info

(define (riscv-info arch width clo-trampoline-size)
  (cpu-make-info
    arch                    ;; Arch name
    width                   ;; Word width
    'le                     ;; Endianness
    #t                      ;; Load-store architecture?
    0                       ;; Frame offset
    clo-trampoline-size     ;; Closure trampoline size
    riscv-primitive-table   ;; Primitive table
    cpu-default-nb-gvm-regs ;; GVM register count
    cpu-default-nb-arg-regs ;; GVM register count for passing arguments
    riscv-registers         ;; Main registers
    (riscv-s10)             ;; Processor state pointer (PS)
    (riscv-sp)              ;; Stack pointer (SP)
    (riscv-s11)))           ;; Heap pointer (HP)

(define riscv-registers
  (vector
    (riscv-s2)   ;; R0
    (riscv-s3)   ;; R1
    (riscv-s4)   ;; R2
    (riscv-s5)   ;; R3
    (riscv-s6)   ;; R4
    (riscv-s7)   ;; TMP0
    (riscv-s8))) ;; TMP1

;;------------------------------------------------------------------------------

;; RISC-V Abstract machine instructions

(define (riscv-instructions)
  (make-instruction-dictionnary
    riscv-label-align           ;; am-lbl
    riscv-data-instr            ;; am-data
    riscv-mov-instr             ;; am-mov
    riscv-add-instr             ;; am-add
    riscv-sub-instr             ;; am-sub
    riscv-mul-instr             ;; am-mul
    riscv-div-instr             ;; am-div
    riscv-jmp-instr             ;; am-jmp
    riscv-cmp-jump-instr        ;; am-compare-jump
    riscv-cmp-move-instr))      ;; am-compare-move

(define (make-riscv-opnd opnd)
  (cond
    ((reg-opnd? opnd) opnd)
    ((int-opnd? opnd) (riscv-imm-int (int-opnd-value opnd)))
    ((lbl-opnd? opnd) (riscv-imm-lbl (lbl-opnd-label opnd) (lbl-opnd-offset opnd)))
    (else (compiler-internal-error "make-riscv-opnd - Unknown opnd: " opnd))))

(define (riscv-label-align cgc label-opnd #!optional (align #f))
  (if align ; XXX NOP in RV32I is 4 bytes with value 0x13
      (asm-align cgc (car align) (cdr align))
      (asm-align cgc (get-word-width cgc) 0))
  (riscv-label cgc (lbl-opnd-label label-opnd)))

(define riscv-data-instr
  (make-am-data riscv-db riscv-dh riscv-dw riscv-dd))

; TODO Deduplicate labels
(define (riscv-load-lbl cgc rd lbl-opnd)
  (let ((label (lbl-opnd-label lbl-opnd)))
    (riscv-load-data cgc rd
      (asm-label-id label) ; XXX
      (lambda (cgc)
        (codegen-fixup-lbl! cgc label (type-tag 'subtyped) #f (get-word-width-bits cgc) 2)))))

; TODO Deduplicate objects
(define (riscv-load-obj cgc rd obj-value)
  (riscv-load-data cgc rd
    (string-append "'" (object->string obj-value)) ; XXX
    (lambda (cgc)
      (codegen-fixup-obj! cgc obj-value (get-word-width-bits cgc) 2 #f))))

; TODO Deduplicate references to global variables
(define (riscv-load-glo cgc rd glo-name)
  (riscv-load-data cgc rd
    (string-append "&global[" (symbol->string glo-name) "]") ; XXX
    (lambda (cgc)
      (codegen-fixup-glo! cgc glo-name (get-word-width-bits cgc) 2 #f))))

(define (riscv-load-data cgc rd ref-name place-data)
  (define cgc-format? (codegen-context-listing-format cgc))

  (codegen-context-listing-format-set! cgc #f)
  (if (= (get-word-width cgc) 8)
      (begin
        ; Hack to load value
        (riscv-jal cgc (riscv-s7) (riscv-imm-int 12 'J))
        (riscv-ld cgc rd (riscv-s7) (riscv-imm-int 0))

        ; Worst case of load immediate
        ; (riscv-lui cgc rd (riscv-imm-int 0 'U))
        ; (riscv-addiw cgc rd rd (riscv-imm-int 0))
        ; (riscv-slli cgc rd rd 0)
        ; (riscv-addi cgc rd rd (riscv-imm-int 0))
        ; (riscv-slli cgc rd rd 0)
        ; (riscv-addi cgc rd rd (riscv-imm-int 0))
        ;; (riscv-slli cgc rd rd 0)
        ;; (riscv-addi cgc rd rd (riscv-imm-int 0))
        )
      (begin
        (riscv-lui cgc rd (riscv-imm-int 0 'U))
        ; (riscv-addi cgc rd rd (riscv-imm-int 0))
        ))

  (if cgc-format?
      (let ((sym (if ref-name
                     (if (symbol? ref-name)
                         (symbol->string ref-name)
                         ref-name)
                     "???")))
        (riscv-listing cgc "li" rd sym)
        (codegen-context-listing-format-set! cgc cgc-format?)))

  (place-data cgc))

(define (riscv-mov-instr cgc dst src #!optional (width #f))
  (define (with-reg func)
    (if (reg-opnd? dst)
        (func (make-riscv-opnd dst))
        (get-free-register cgc (list dst src)
          (lambda (reg)
            (func (make-riscv-opnd reg))))))

  (define (unaligned-mem-opnd? mem-opnd)
    (not (= 0 (modulo (mem-opnd-offset mem-opnd) (get-word-width cgc))))) ; XXX

  (define (regular-move src)
    (if (not (equal? dst src))
        (let ((64-bit? (= (get-word-width cgc) 8)))
          (cond
            ((reg-opnd? dst)
             (riscv-mv cgc (make-riscv-opnd dst) src))
            ((glo-opnd? dst)
             (get-free-register cgc
               (list dst src src) ; XXX
               (lambda (reg)
                 (riscv-load-glo cgc reg (glo-opnd-name dst))
                 ((if 64-bit? riscv-sd riscv-sw) cgc reg src (riscv-imm-int 0 'S))))) ; XXX
            ((mem-opnd? dst)
             (if (unaligned-mem-opnd? dst)
                 (get-free-register cgc
                   (list dst src src) ; XXX
                   (lambda (reg)
                     (am-add cgc reg (mem-opnd-base dst) (int-opnd (mem-opnd-offset dst)))
                     ((if 64-bit? riscv-sd riscv-sw) cgc reg src (riscv-imm-int 0 'S)))) ; XXX
                 ((if 64-bit? riscv-sd riscv-sw) cgc (mem-opnd-base dst) src (riscv-imm-int (mem-opnd-offset dst) 'S)))) ; XXX
            (else
              (compiler-internal-error
                "riscv-mov-instr - Unknown or incompatible destination: " dst))))))

  (if (not (equal? dst src))
      (let ((64-bit? (= (get-word-width cgc) 8)))
        (cond
          ((reg-opnd? src)
           (regular-move (make-riscv-opnd src)))
          ((int-opnd? src)
           (with-reg
             (lambda (reg)
               (riscv-li cgc reg (make-riscv-opnd src))
               (regular-move reg))))
          ((lbl-opnd? src)
           (with-reg
             (lambda (reg)
               (riscv-load-lbl cgc reg src)
               (regular-move reg))))
          ((glo-opnd? src)
           (with-reg
             (lambda (reg)
               (riscv-load-glo cgc reg (glo-opnd-name src))
               ((if 64-bit? riscv-ld riscv-lw) cgc reg reg (riscv-imm-int 0)) ; XXX
               (regular-move reg))))
          ((obj-opnd? src)
           (with-reg
             (lambda (reg)
               (riscv-load-obj cgc reg (obj-opnd-value src))
               (regular-move reg))))
          ((mem-opnd? src)
           (with-reg
             (lambda (reg)
               (if (unaligned-mem-opnd? src)
                   (begin
                     (am-add cgc reg (mem-opnd-base src) (int-opnd (mem-opnd-offset src)))
                     ((if 64-bit? riscv-ld riscv-lw) cgc reg reg (riscv-imm-int 0))) ; XXX
                   ((if 64-bit? riscv-ld riscv-lw) cgc reg (mem-opnd-base src) (riscv-imm-int (mem-opnd-offset src)))) ; XXX
               (regular-move reg))))
          (else
            (compiler-internal-error "Cannot move : " dst " <- " src))))))

(define (riscv-arith-instr instr cgc dest opnd1 opnd2)
  (define (with-dest-reg dst)
    (load-multiple-if-necessary
      cgc
      '((reg) (reg int))
      (list opnd1 opnd2)
      (lambda (opnd1 opnd2) ; XXX addw, subw, addiw
        (cond ((reg-opnd? opnd2)
               (instr cgc dst opnd1 opnd2))
              ((in-range? -2048 2047 (int-opnd-value opnd2))
               (riscv-addi cgc dst opnd1 (make-riscv-opnd opnd2)))
              (else
                (let ((use-reg
                        (lambda (reg)
                          (am-mov cgc reg opnd2)
                          (instr cgc dst opnd1 reg))))
                  (if (equal? dst opnd1)
                      (get-free-register cgc (list dest opnd1 opnd2) use-reg)
                      (use-reg dst)))))
        (am-mov cgc dest dst))))

  (if (reg-opnd? dest)
      (with-dest-reg dest)
      (get-free-register cgc (list dest opnd1 opnd2) with-dest-reg)))


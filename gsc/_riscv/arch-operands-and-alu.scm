(riscv-implement)

;;;============================================================================

;;; Architecture selection (either RV32I or RV64I).

(define (riscv-arch-set! cgc arch)
  (codegen-context-arch-set! cgc arch))

(define (riscv-64bit-mode? cgc)
  (eq? (codegen-context-arch cgc) 'RV64I))

(define (riscv-word-width cgc)
  (if (riscv-64bit-mode? cgc) 64 32))

(define-macro (riscv-assert-64bit-mode cgc)
  `(assert (riscv-64bit-mode? ,cgc)
    "instruction only valid for RV64I"))

(define-macro (riscv-assert-32bit-mode cgc)
  `(assert (not (riscv-64bit-mode? ,cgc))
    "instruction only valid for RV32I"))

;;;----------------------------------------------------------------------------

;;; Instruction operands.

(define (riscv-imm? x) (pair? x))

(define (riscv-imm-int value #!optional (type 'I)) (cons type value))
(define (riscv-imm-int? x) (and (pair? x) (symbol? (car x)) (number? (cdr x)))) ; XXX
(define (riscv-imm-int-type x) (car x))
(define (riscv-imm-int-value x) (cdr x))

(define (riscv-imm-lbl label #!optional (offset 4)) (cons offset label)) ; XXX
(define (riscv-imm-lbl? x) (and (pair? x) (fixnum? (car x)) (vector? (cdr x))))
(define (riscv-imm-lbl-offset x) (car x))
(define (riscv-imm-lbl-label x) (cdr x))

(define (riscv-imm->instr imm)
  (let ((val (riscv-imm-int-value imm)))
    (fxand
      #xffffffff
      (case (riscv-imm-int-type imm)
        ((I) (fxarithmetic-shift val 20))
        ((S) (fx+ (fxarithmetic-shift (fxand val #x1f) 7)
                  (fxarithmetic-shift (fxand val #xfe0) 20)))
        ((B) (assert (fxeven? val)
                     "invalid immediate value")
             (fx+ (fxarithmetic-shift (fxand val #x800) -4)
                  (fxarithmetic-shift (fxand val #x1e) 7)
                  (fxarithmetic-shift (fxand val #x7e0) 20)
                  (fxarithmetic-shift (fxand val #x1000) 19)))
        ((U) (assert (fxzero? (fxand val #xfff))
                     "invalid immediate value")
             val)
        ((J) (assert (fxeven? val)
                     "invalid immediate value")
             (fx+ (fxand val #xff000)
                  (fxarithmetic-shift (fxand val #x800) 9)
                  (fxarithmetic-shift (fxand val #x7fe) 20)
                  (fxarithmetic-shift (fxand val #x100000) 11)))
        (else (error "invalid immediate type" imm))))))

;;;----------------------------------------------------------------------------

;;; Listing generation.

(define (riscv-listing cgc mnemonic . opnds)

  (define (opnd-format opnd)
    (cond ((riscv-reg? opnd)
           (riscv-register-name opnd))
          ((riscv-imm? opnd)
           (cond ((riscv-imm-int? opnd)
                  (riscv-imm-int-value opnd))
                 ((riscv-imm-lbl? opnd)
                  (asm-label-name (riscv-imm-lbl-label opnd)))
                 (else
                   (error "unsupported immediate" opnd))))
          (else
            opnd)))

  (define (instr-format)
    (let ((operands (asm-separated-list (map opnd-format opnds) ", ")))
      (cons #\tab
            (cons mnemonic
                  (if (pair? operands)
                      (cons #\tab operands)
                      '())))))

  (asm-listing cgc (instr-format)))

;;;----------------------------------------------------------------------------

;;; Pseudo operations.

(define (riscv-label cgc label)
  (asm-label cgc label)
  (if (codegen-context-listing-format cgc)
      (asm-listing cgc (list (asm-label-name label) ":"))))

(define (riscv-db cgc . elems)
  (riscv-data-elems cgc elems 8))

(define (riscv-d2b cgc . elems)
  (riscv-data-elems cgc elems 16))

(define (riscv-dh cgc . elems)
  (riscv-data-elems cgc elems 16))

(define (riscv-ds cgc . elems)
  (riscv-data-elems cgc elems 16))

(define (riscv-d4b cgc . elems)
  (riscv-data-elems cgc elems 32))

(define (riscv-dw cgc . elems)
  (riscv-data-elems cgc elems 32))

(define (riscv-dl cgc . elems)
  (riscv-data-elems cgc elems 32))

(define (riscv-d8b cgc . elems)
  (riscv-data-elems cgc elems 64))

(define (riscv-dd cgc . elems)
  (riscv-data-elems cgc elems 64))

(define (riscv-dq cgc . elems)
  (riscv-data-elems cgc elems 64))

(define (riscv-data-elems cgc elems width) ; XXX

  (define max-per-line 4)

  (let ((v (list->vector elems)))
    (let loop1 ((i 0))
      (if (fx< i (vector-length v))
          (let ((lim (fxmin (fx+ i max-per-line) (vector-length v))))
            (let loop2 ((j i) (rev-lst '()))
              (if (fx< j lim)
                  (let ((x (vector-ref v j)))
                    (asm-int-le cgc x width)
                    (loop2 (fx+ j 1) (cons x rev-lst)))
                  (begin
                    (if (codegen-context-listing-format cgc)
                        (asm-listing
                          cgc
                          (list #\tab
                                (cond ((fx= width 8)  ".byte")
                                      ((fx= width 16) ".half")
                                      ((fx= width 32) ".word")
                                      ((fx= width 64) ".dword")
                                      (else (error "unknown data width")))
                                #\tab
                                (asm-separated-list (reverse rev-lst) ","))))
                    (loop1 lim)))))))))

;;;----------------------------------------------------------------------------

;;; XXX Pseudo instructions.

; (define (riscv-la cgc rd symbol))
; (define (riscv-lb cgc rd symbol))
; (define (riscv-lh cgc rd symbol))
; (define (riscv-lw cgc rd symbol))
; (define (riscv-ld cgc rd symbol))
; (define (riscv-sb cgc rd symbol rt))
; (define (riscv-sh cgc rd symbol rt))
; (define (riscv-sw cgc rd symbol rt))
; (define (riscv-sd cgc rd symbol rt))

(define (riscv-nop cgc)
  (riscv-addi cgc (riscv-x0) (riscv-x0) (riscv-imm-int 0)))
(define (riscv-li cgc rd immediate) ; XXX Implementation inspired from LLVM
  (let* ((val (riscv-imm-int-value immediate))
         (lo12 (- (bitwise-and (+ val #x800) #xfff) #x800))
         (hi52 (arithmetic-shift (+ val #x800) -12)))
    (if (and (>= val -2147483648) (<= val 2147483647))
        (let ((hi20 (bitwise-and hi52 #xfffff)))
          (if (not (zero? hi20))
              (riscv-lui cgc rd (riscv-imm-int (arithmetic-shift hi20 12) 'U)))
          (if (or (not (zero? lo12)) (zero? hi20))
              (let ((instr (if (riscv-64bit-mode? cgc) riscv-addiw riscv-addi))
                    (rs (if (zero? hi20) (riscv-x0) rd)))
                (instr cgc rd rs (riscv-imm-int lo12)))))
        (begin
          (riscv-assert-64bit-mode cgc)
          (let* ((shamt (+ 12 (first-set-bit (asm-unsigned-lo64 hi52))))
                 (hi52 (arithmetic-shift
                         (asm-signed-lo64 (arithmetic-shift
                                            (arithmetic-shift hi52 (- (- shamt 12)))
                                            shamt))
                         (- shamt))))
            (riscv-li cgc rd (riscv-imm-int hi52))
            (riscv-slli cgc rd rd shamt)
            (if (not (zero? lo12))
                (riscv-addi cgc rd rd (riscv-imm-int lo12))))))))
(define (riscv-mv cgc rd rs)
  (riscv-addi cgc rd rs (riscv-imm-int 0)))
(define (riscv-not cgc rd rs)
  (riscv-xori cgc rd rs (riscv-imm-int -1)))
(define (riscv-neg cgc rd rs)
  (riscv-sub cgc rd (riscv-x0) rs))
(define (riscv-negw cgc rd rs)
  (riscv-subw cgc rd (riscv-x0) rs))
(define (riscv-sext.w cgc rd rs)
  (riscv-addiw cgc rd rs (riscv-imm-int 0)))
(define (riscv-seqz cgc rd rs)
  (riscv-sltiu cgc rd rs (riscv-imm-int 1)))
(define (riscv-snez cgc rd rs)
  (riscv-sltu cgc rd (riscv-x0) rs))
(define (riscv-sltz cgc rd rs)
  (riscv-slt cgc rd rs (riscv-x0)))
(define (riscv-sgtz cgc rd rs)
  (riscv-slt cgc rd (riscv-x0) rs))

(define (riscv-beqz cgc rs offset)
  (riscv-beq cgc rs (riscv-x0) offset))
(define (riscv-bnez cgc rs offset)
  (riscv-bne cgc rs (riscv-x0) offset))
(define (riscv-blez cgc rs offset)
  (riscv-bge cgc (riscv-x0) rs offset))
(define (riscv-bgez cgc rs offset)
  (riscv-bge cgc rs (riscv-x0) offset))
(define (riscv-bltz cgc rs offset)
  (riscv-blt cgc rs (riscv-x0) offset))
(define (riscv-bgtz cgc rs offset)
  (riscv-blt cgc (riscv-x0) rs offset))

(define (riscv-bgt cgc rs rt offset)
  (riscv-blt cgc rt rs offset))
(define (riscv-ble cgc rs rt offset)
  (riscv-bge cgc rt rs offset))
(define (riscv-bgtu cgc rs rt offset)
  (riscv-bltu cgc rt rs offset))
(define (riscv-bleu cgc rs rt offset)
  (riscv-bgeu cgc rt rs offset))

(define (riscv-j cgc offset)
  (riscv-jal cgc (riscv-x0) offset))

;;;----------------------------------------------------------------------------

;;; ARM instructions: LSL, LSR, ASR, and ROR.

(define (arm-lsl cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-shift cgc rd opnd1 opnd2 condition 0 0))

(define (arm-lsls cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-shift cgc rd opnd1 opnd2 condition 0 1))

(define (arm-lsr cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-shift cgc rd opnd1 opnd2 condition 1 0))

(define (arm-lsrs cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-shift cgc rd opnd1 opnd2 condition 1 1))

(define (arm-asr cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-shift cgc rd opnd1 opnd2 condition 2 0))

(define (arm-asrs cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-shift cgc rd opnd1 opnd2 condition 2 1))

(define (arm-ror cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-shift cgc rd opnd1 opnd2 condition 3 0))

(define (arm-rors cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-shift cgc rd opnd1 opnd2 condition 3 1))

(define (arm-shift cgc rd opnd1 opnd2 condition op set-flags)

  (assert (and (arm-reg? rd)
               (or (arm-reg? opnd1)
                   (arm-imm-int? opnd1))
               (or (not opnd2)
                   (and (arm-reg? opnd1)
                        (or (arm-reg? opnd2)
                            (arm-imm-int? opnd2)))))
          "invalid operands")

  (let* ((d (arm-reg-field rd))
         (s (if opnd2 (arm-reg-field opnd1) d))
         (opnd (if opnd2 opnd2 opnd1)))

    (if (arm-thumb-mode? cgc)

        (begin

          (assert (eqv? condition (arm-cond-al))
                  "thumb instructions are unconditionnal")

          ; (assert (fx= set-flags 1)
          ;         "thumb instruction implicitly sets flags")

          (assert (and (fx<= d 7) (fx<= s 7))
                  "thumb instruction must use low registers")

          (cond ((arm-imm-int? opnd)

                 (let ((imm (arm-imm-int-value opnd)))

                   (assert (not (fx= op 3))
                           "thumb does not support ror with immediate operand")

                   (asm-16-le cgc
                              (fx+ d
                                   (fxarithmetic-shift-left s 3)
                                   (fxarithmetic-shift-left
                                    (fxand imm 31)
                                    6)
                                   (fxarithmetic-shift-left
                                    (if (fx= imm 0) 0 op)
                                    11)))))

                (else

                 (assert (and (fx= d s)
                              (arm-reg? opnd)
                              (arm-low-reg? opnd))
                         "invalid operands")

                 (asm-16-le cgc
                            (fx+ d
                                 (fxarithmetic-shift-left
                                  (arm-reg-field opnd)
                                  3)
                                 (fxarithmetic-shift-left
                                  (if (fx= op 3) 7 (fx+ op 2))
                                  6)
                                 #x4000)))))


        (begin

          (cond ((arm-imm-int? opnd)

                 (let ((imm (arm-imm-int-value opnd)))
                   (asm-16-le cgc
                              (fx+ s
                                   (fxarithmetic-shift-left
                                    (if (fx= imm 0) 0 op)
                                    5)
                                   (fxarithmetic-shift-left
                                    (fxand imm 31)
                                    7)
                                   (fxarithmetic-shift-left d 12)))))

                (else

                 (assert (arm-reg? opnd)
                         "invalid operands")

                 (asm-16-le cgc
                            (fx+ s
                                 (fxarithmetic-shift-left op 5)
                                 (fxarithmetic-shift-left
                                  (arm-reg-field opnd)
                                  8)
                                 (fxarithmetic-shift-left d 12)
                                 #x0010))))

          (asm-16-le cgc
                     (fx+ (fxarithmetic-shift-left set-flags 4)
                          (fxarithmetic-shift-left condition 12)
                          #x01a0)))))

  (if (codegen-context-listing-format cgc)
      (arm-listing
       cgc
       (list (vector-ref
              '#("lsl" "lsr" "asr" "ror")
              op)
             (arm-condition-name* condition)
             (if (and (fx= set-flags 1) (not (arm-thumb-mode? cgc))) "s" ""))
       rd
       opnd1
       opnd2)))

;;;----------------------------------------------------------------------------

;;; ARM instructions: ADD and SUB.

(define (arm-add cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-add-sub cgc rd opnd1 opnd2 condition 0 0))

(define (arm-adds cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-add-sub cgc rd opnd1 opnd2 condition 0 1))

(define (arm-sub cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-add-sub cgc rd opnd1 opnd2 condition 1 0))

(define (arm-subs cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-add-sub cgc rd opnd1 opnd2 condition 1 1))

(define (arm-add-sub cgc rd opnd1 opnd2 condition op set-flags)

  (assert (and (arm-reg? rd)
               (or (arm-reg? opnd1)
                   (arm-imm-int? opnd1))
               (or (not opnd2)
                   (and (arm-reg? opnd1)
                        (or (arm-reg? opnd2)
                            (arm-imm-int? opnd2)))))
          "invalid operands")

  (let* ((d (arm-reg-field rd))
         (s (if opnd2 (arm-reg-field opnd1) d))
         (opnd (if opnd2 opnd2 opnd1)))

    (if (arm-thumb-mode? cgc)

        (begin

          (assert (eqv? condition (arm-cond-al))
                  "thumb instructions are unconditionnal")

          (cond ((arm-imm-int? opnd)

                 (let ((imm (arm-imm-int-value opnd)))
                   (cond ((and (fx= d 13) (fx= s 13)) ;; add/sub sp, #imm10

                          (assert (and (fx>= imm 0)
                                       (fx<= imm 511)
                                       (fx= 0 (fxand imm 3)))
                                  "invalid operands")

                          ; (assert (fx= set-flags 0)
                          ;         "thumb instruction can't set flags")

                          (asm-16-le cgc
                                     (fx+ (fxarithmetic-shift-right imm 2)
                                          (fxarithmetic-shift-left op 7)
                                          #xb000)))

                         ((or (fx= s 13) (fx= s 15)) ;; add rd, sp/pc, #imm10

                          (assert (fx= op 0)
                                  "invalid operands for sub")

                          (assert (and (fx>= imm 0)
                                       (fx<= imm 1023)
                                       (fx= 0 (fxand imm 3)))
                                  "invalid operands")

                          ; (assert (fx= set-flags 0)
                          ;         "thumb instruction can't set flags")

                          (asm-16-le cgc
                                     (fx+ (fxarithmetic-shift-right imm 2)
                                          (fxarithmetic-shift-left d 8)
                                          (if (fx= s 13) #xa800 #xa000))))

                         ((fx<= imm 7) ;; add/sub rd, rs, #imm3

                          (assert (fx>= imm 0)
                                  "invalid operands")

                          (asm-16-le cgc
                                     (fx+ d
                                          (fxarithmetic-shift-left s 3)
                                          (fxarithmetic-shift-left imm 6)
                                          (fxarithmetic-shift-left op 9)
                                          #x1c00)))

                         (else

                          (assert (and (fx>= imm 0)
                                       (fx<= imm 255)
                                       (fx= d s)) ;; add/sub rd, #imm8
                                  "invalid operands")

                          ; (assert (fx= set-flags 1)
                          ;         "thumb instruction implicitly sets flags")

                          (asm-16-le cgc
                                     (fx+ imm
                                          (fxarithmetic-shift-left d 8)
                                          (fxarithmetic-shift-left op 11)
                                          #x3000))))))

                (else

                 (assert (arm-reg? opnd)
                         "invalid operands")

                 (let ((n (arm-reg-field opnd)))
                   (cond ((and (fx<= d 7) (fx<= s 7) (fx<= n 7))

                          ; (assert (fx= set-flags 1)
                          ;         "thumb instruction implicitly sets flags")

                          (asm-16-le cgc
                                     (fx+ d
                                          (fxarithmetic-shift-left s 3)
                                          (fxarithmetic-shift-left n 6)
                                          (fxarithmetic-shift-left op 9)
                                          #x1800)))

                         (else

                          (assert (fx= op 0)
                                  "invalid operands for sub")

                          (assert (fx= d s)
                                  "invalid operands")

                          ; (assert (fx= set-flags 0)
                          ;         "thumb instruction can't set flags")

                          (asm-16-le cgc
                                     (fx+ (fxand d 7)
                                          (fxarithmetic-shift-left n 3)
                                          (fxarithmetic-shift-left (fxand d 8) 4)
                                          #x4400))))))))

        (arm-data-instr cgc
                        d
                        s
                        opnd
                        condition
                        (fx+ set-flags
                             (if (fx= op 0) 8 4)))))

  (if (codegen-context-listing-format cgc)
      (arm-listing
       cgc
       (list (vector-ref
              '#("add" "sub")
              op)
             (arm-condition-name* condition)
             (if (and (fx= set-flags 1) (not (arm-thumb-mode? cgc))) "s" ""))
       rd
       opnd1
       opnd2)))

;;;----------------------------------------------------------------------------

;;; ARM instructions: AND, EOR, ADC, SBC, ORR, and BIC.

(define (arm-and cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition #b0000 0))

(define (arm-ands cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition #b0000 1))

(define (arm-eor cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition #b0001 0))

(define (arm-eors cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition #b0001 1))

(define (arm-adc cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition #b0101 0))

(define (arm-adcs cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition #b0101 1))

(define (arm-sbc cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition #b0110 0))

(define (arm-sbcs cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition #b0110 1))

(define (arm-orr cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition #b1100 0))

(define (arm-orrs cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition #b1100 1))

(define (arm-bic cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition #b1110 0))

(define (arm-bics cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition #b1110 1))

(define (arm-and-eor-adc-sbc-orr-bic cgc rd opnd1 opnd2 condition op set-flags)

  (assert (and (arm-reg? rd)
               (or (arm-reg? opnd1)
                   (arm-imm-int? opnd1))
               (or (not opnd2)
                   (and (arm-reg? opnd1)
                        (or (arm-reg? opnd2)
                            (arm-imm-int? opnd2)))))
          "invalid operands")

  (let* ((d (arm-reg-field rd))
         (s (if opnd2 (arm-reg-field opnd1) d))
         (opnd (if opnd2 opnd2 opnd1)))

    (if (arm-thumb-mode? cgc)

        (begin

          (assert (eqv? condition (arm-cond-al))
                  "thumb instructions are unconditionnal")

          (assert (arm-reg? opnd)
                  "invalid operands")

          (let ((n (arm-reg-field opnd)))

            (assert (and (fx<= d 7) (fx= s d) (fx<= n 7))
                    "thumb instruction must use low registers")

            ; (assert (fx= set-flags 1)
            ;         "thumb instruction implicitly sets flags")

            (asm-16-le cgc
                       (fx+ d
                            (fxarithmetic-shift-left n 3)
                            (fxarithmetic-shift-left op 6)
                            #x4000))))

        (arm-data-instr cgc
                        d
                        s
                        opnd
                        condition
                        (fx+ set-flags
                             (fxarithmetic-shift-left op 1)))))

  (if (codegen-context-listing-format cgc)
      (arm-listing
       cgc
       (list (vector-ref
              '#("and" "eor" "???" "???"
                 "???" "adc" "sbc" "???"
                 "???" "???" "???" "???"
                 "orr" "???" "bic")
              op)
             (arm-condition-name* condition)
             (if (and (fx= set-flags 1) (not (arm-thumb-mode? cgc))) "s" ""))
       rd
       opnd1
       opnd2)))

;;;----------------------------------------------------------------------------

;;; ARM instructions: RSB and RSC.

(define (arm-rsb cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-rev-sub cgc rd opnd1 opnd2 condition 0 0))

(define (arm-rsbs cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-rev-sub cgc rd opnd1 opnd2 condition 0 1))

(define (arm-rsc cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-rev-sub cgc rd opnd1 opnd2 condition 1 0))

(define (arm-rscs cgc rd opnd1 #!optional (opnd2 #f) (condition (arm-cond-al)))
  (arm-rev-sub cgc rd opnd1 opnd2 condition 1 1))

(define (arm-rev-sub cgc rd opnd1 opnd2 condition op set-flags)

  (assert (and (arm-reg? rd)
               (or (arm-reg? opnd1)
                   (arm-imm-int? opnd1))
               (or (not opnd2)
                   (and (arm-reg? opnd1)
                        (or (arm-reg? opnd2)
                            (arm-imm-int? opnd2)))))
          "invalid operands")

  (assert (not (arm-thumb-mode? cgc))
          "invalid instruction on thumb")

  (let* ((d (arm-reg-field rd))
         (s (if opnd2 (arm-reg-field opnd1) d))
         (opnd (if opnd2 opnd2 opnd1)))

    (arm-data-instr cgc
                    d
                    s
                    opnd
                    condition
                    (fx+ set-flags
                         (fxarithmetic-shift-left op 3)
                         #b00110)))

  (if (codegen-context-listing-format cgc)
      (arm-listing
       cgc
       (list (vector-ref
              '#("rsb" "rsc")
              op)
             (arm-condition-name* condition)
             (if (and (fx= set-flags 1) (not (arm-thumb-mode? cgc))) "s" ""))
       rd
       opnd1
       opnd2)))

;;;----------------------------------------------------------------------------

;;; ARM instruction: NEG.

(define (arm-neg cgc rd rs #!optional (condition (arm-cond-al)))
  (arm-negate cgc rd rs condition 0))

(define (arm-negs cgc rd rs #!optional (condition (arm-cond-al)))
  (arm-negate cgc rd rs condition 1))

(define (arm-negate cgc rd rs condition set-flags)

  (assert (and (arm-reg? rd)
               (arm-reg? rs))
          "invalid operands")

  (let ((d (arm-reg-field rd))
        (s (arm-reg-field rs)))

    (if (arm-thumb-mode? cgc)

        (begin

          (assert (eqv? condition (arm-cond-al))
                  "thumb instructions are unconditionnal")

          (assert (and (fx<= d 7) (fx<= s 7))
                  "thumb instruction must use low registers")

          ; (assert (fx= set-flags 1)
          ;         "thumb instruction implicitly sets flags")

          (asm-16-le cgc
                     (fx+ d
                          (fxarithmetic-shift-left s 3)
                          (fxarithmetic-shift-left #b1001 6)
                          #x4000)))

        (arm-data-instr cgc
                        d
                        s
                        (arm-imm-int 0)
                        condition
                        (fx+ set-flags
                             #b00110))))

  (if (codegen-context-listing-format cgc)
      (arm-listing
       cgc
       (list "neg"
             (arm-condition-name* condition)
             (if (and (fx= set-flags 1) (not (arm-thumb-mode? cgc))) "s" ""))
       rd
       rs)))


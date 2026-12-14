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

;;;----------------------------------------------------------------------------

;;; ARM instructions: TST, TEQ, and CMN.

(define (arm-tst cgc rs opnd #!optional (condition (arm-cond-al)))
  (arm-tst-teq-cmn cgc rs opnd condition #b1000))

(define (arm-teq cgc rs opnd #!optional (condition (arm-cond-al)))
  (arm-tst-teq-cmn cgc rs opnd condition #b1001))

(define (arm-cmn cgc rs opnd #!optional (condition (arm-cond-al)))
  (arm-tst-teq-cmn cgc rs opnd condition #b1011))

(define (arm-tst-teq-cmn cgc rs opnd condition op)

  (assert (and (arm-reg? rs)
               (or (arm-reg? opnd)
                   (arm-imm-int? opnd)))
          "invalid operands")

  (let ((s (arm-reg-field rs)))

    (if (arm-thumb-mode? cgc)

        (begin

          (assert (eqv? condition (arm-cond-al))
                  "thumb instructions are unconditionnal")

          (assert (not (fx= op 9))
                  "thumb does not support teq")

          (assert (arm-reg? opnd)
                  "invalid operands")

          (let ((n (arm-reg-field opnd)))

            (assert (and (fx<= s 7) (fx<= n 7))
                    "thumb instruction must use low registers")

            (asm-16-le cgc
                       (fx+ s
                            (fxarithmetic-shift-left n 3)
                            (fxarithmetic-shift-left op 6)
                            #x4000))))

        (arm-data-instr cgc
                        0
                        s
                        opnd
                        condition
                        (fx+ 1
                             (fxarithmetic-shift-left op 1)))))

  (if (codegen-context-listing-format cgc)
      (arm-listing
       cgc
       (list (vector-ref
              '#("tst" "teq" "cmp" "cmn")
              (fx- op 8))
             (arm-condition-name* condition))
       rs
       opnd)))

;;;----------------------------------------------------------------------------

;;; ARM instruction: CMP.

(define (arm-cmp cgc rs opnd #!optional (condition (arm-cond-al)))

  (assert (and (arm-reg? rs)
               (or (arm-reg? opnd)
                   (arm-imm-int? opnd)))
          "invalid operands")

  (let ((s (arm-reg-field rs)))

    (if (arm-thumb-mode? cgc)

        (begin

          (assert (eqv? condition (arm-cond-al))
                  "thumb instructions are unconditionnal")

          (cond ((arm-imm-int? opnd)

                 (let ((imm (arm-imm-int-value opnd)))

                   (assert (and (fx>= imm 0)
                                (fx<= imm 255))
                           "invalid operands")

                   (asm-16-le cgc
                              (fx+ imm
                                   (fxarithmetic-shift-left s 8)
                                   #x2800))))

                (else

                 (assert (arm-reg? opnd)
                         "invalid operands")

                 (let ((n (arm-reg-field opnd)))
                   (cond ((and (fx<= s 7) (fx<= n 7))

                          (asm-16-le cgc
                                     (fx+ s
                                          (fxarithmetic-shift-left n 3)
                                          #x4280)))

                         (else

                          (asm-16-le cgc
                                     (fx+ (fxand s 7)
                                          (fxarithmetic-shift-left n 3)
                                          (fxarithmetic-shift-left (fxand s 8) 4)
                                          #x4500))))))))

        (arm-data-instr cgc
                        0
                        s
                        opnd
                        condition
                        #b10101)))

  (if (codegen-context-listing-format cgc)
      (arm-listing
       cgc
       (list "cmp"
             (arm-condition-name* condition))
       rs
       opnd)))

;;;----------------------------------------------------------------------------

;;; ARM instructions: MOV and MVN.

(define (arm-mov cgc rd opnd #!optional (condition (arm-cond-al)))
  (arm-move cgc rd opnd condition 0 0))

(define (arm-movs cgc rd opnd #!optional (condition (arm-cond-al)))
  (arm-move cgc rd opnd condition 0 1))

(define (arm-mvn cgc rd opnd #!optional (condition (arm-cond-al)))
  (arm-move cgc rd opnd condition 1 0))

(define (arm-mvns cgc rd opnd #!optional (condition (arm-cond-al)))
  (arm-move cgc rd opnd condition 1 1))

(define (arm-move cgc rd opnd condition op set-flags)

  (assert (and (arm-reg? rd)
               (or (arm-reg? opnd)
                   (arm-imm-int? opnd)))
          "invalid operands")

  (let ((d (arm-reg-field rd)))

    (if (arm-thumb-mode? cgc)

        (begin

          (assert (eqv? condition (arm-cond-al))
                  "thumb instructions are unconditionnal")

          (cond ((and (fx= op 0) ;; mov?
                      (arm-imm-int? opnd))

                 (let ((imm (arm-imm-int-value opnd)))

                   (assert (and (fx>= imm 0)
                                (fx<= imm 255))
                           "invalid operands")

                  ;  (assert (fx= set-flags 1)
                  ;          "thumb instruction implicitly sets flags")

                   (asm-16-le cgc
                              (fx+ imm
                                   (fxarithmetic-shift-left d 8)
                                   #x2000))))

                (else

                 (assert (arm-reg? opnd)
                         "invalid operands")

                 (let ((n (arm-reg-field opnd)))
                   (cond ((and (fx<= d 7) (fx<= n 7))

                          ; (assert (fx= set-flags 1)
                          ;         "thumb instruction implicitly sets flags")

                          (asm-16-le cgc
                                     (fx+ d
                                          (fxarithmetic-shift-left n 3)
                                          (if (fx= op 0)
                                              #x1c00
                                              #x43c0))))

                         (else

                          (assert (fx= op 0)
                                  "invalid operands")

                          ; (assert (fx= set-flags 0)
                          ;         "thumb instruction can't set flags")

                          (asm-16-le cgc
                                     (fx+ (fxand d 7)
                                          (fxarithmetic-shift-left n 3)
                                          (fxarithmetic-shift-left (fxand d 8) 4)
                                          #x4600))))))))

        (arm-data-instr cgc
                        d
                        0
                        opnd
                        condition
                        (fx+ set-flags
                             (fxarithmetic-shift-left op 2)
                             #b11010))))

  (if (codegen-context-listing-format cgc)
      (arm-listing
       cgc
       (list (vector-ref
              '#("mov" "mvn")
              op)
             (arm-condition-name* condition)
             (if (and (fx= set-flags 1) (not (arm-thumb-mode? cgc))) "s" ""))
       rd
       opnd)))

;;;----------------------------------------------------------------------------

;;; ARM instructions: MUL and MLA.

(define (arm-mul cgc rd rm #!optional (rs #f) (rn #f) (condition (arm-cond-al)))
  (arm-multiply cgc rd rm rs rn condition 0 0))

(define (arm-muls cgc rd rm #!optional (rs #f) (rn #f) (condition (arm-cond-al)))
  (arm-multiply cgc rd rm rs rn condition 0 1))

(define (arm-mla cgc rd rm #!optional (rs #f) (rn #f) (condition (arm-cond-al)))
  (arm-multiply cgc rd rm rs rn condition 1 0))

(define (arm-mlas cgc rd rm #!optional (rs #f) (rn #f) (condition (arm-cond-al)))
  (arm-multiply cgc rd rm rs rn condition 1 1))

(define (arm-multiply cgc rd rm rs rn condition op set-flags)

  (assert (and (arm-reg? rd)
               (arm-reg? rm)
               (if (fx= op 0)
                   (and (or (not rs)
                            (arm-reg? rs))
                        (not rn))
                   (and (arm-reg? rs)
                        (arm-reg? rn))))
          "invalid operands")

  (let* ((d (arm-reg-field rd))
         (m (if rs (arm-reg-field rm) d))
         (s (if rs (arm-reg-field rs) (arm-reg-field rm)))
         (n (if rn (arm-reg-field rn) 0)))

    (if (arm-thumb-mode? cgc)

        (begin

          (assert (eqv? condition (arm-cond-al))
                  "thumb instructions are unconditionnal")

          (assert (fx= op 0)
                  "thumb does not support multiply-accumulate")

          ; (assert (fx= set-flags 1)
          ;         "thumb instruction implicitly sets flags")

          (assert (and (fx<= d 7) (fx<= s 7) (fx= m d))
                  "thumb instruction must use low registers")

          (asm-16-le cgc
                     (fx+ d
                          (fxarithmetic-shift-left s 3)
                          #x4340)))

        (begin

          (asm-16-le cgc
                     (fx+ m
                          (fxarithmetic-shift-left s 8)
                          (fxarithmetic-shift-left n 12)
                          #x0090))
          (asm-16-le cgc
                     (fx+ d
                          (fxarithmetic-shift-left set-flags 4)
                          (fxarithmetic-shift-left op 5)
                          (fxarithmetic-shift-left condition 12))))))

  (if (codegen-context-listing-format cgc)
      (arm-listing
       cgc
       (list (vector-ref
              '#("mul" "mla")
              op)
             (arm-condition-name* condition)
             (if (and (fx= set-flags 1) (not (arm-thumb-mode? cgc))) "s" ""))
       rd
       rm
       rs
       rn)))


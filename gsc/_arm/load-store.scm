;;;----------------------------------------------------------------------------

;;; ARM instructions: LDR, LDRB, STR, and STRB.

(define (arm-ldr cgc
                 rd
                 rb
                 offset
                 #!optional
                 (pre? #t)
                 (write-back? #f)
                 (condition (arm-cond-al)))
  (arm-load-store cgc rd rb offset pre? write-back? condition #t #f))

(define (arm-ldrb cgc
                  rd
                  rb
                  offset
                  #!optional
                  (pre? #t)
                  (write-back? #f)
                  (condition (arm-cond-al)))
  (arm-load-store cgc rd rb offset pre? write-back? condition #t #t))

(define (arm-str cgc
                 rd
                 rb
                 offset
                 #!optional
                 (pre? #t)
                 (write-back? #f)
                 (condition (arm-cond-al)))
  (arm-load-store cgc rd rb offset pre? write-back? condition #f #f))

(define (arm-strb cgc
                  rd
                  rb
                  offset
                  #!optional
                  (pre? #t)
                  (write-back? #f)
                  (condition (arm-cond-al)))
  (arm-load-store cgc rd rb offset pre? write-back? condition #f #t))

(define (arm-load-store cgc rd rb offset pre? write-back? condition load? byte?)

  (define (listing wide?)
    (if (codegen-context-listing-format cgc)
        (arm-listing
         cgc
         (list (vector-ref
                '#("str" "strb" "ldr" "ldrb")
                (fx+ (if load? 2 0) (if byte? 1 0)))
               (arm-condition-name* condition)
               (if wide? ".w" ""))
         rd
         (if pre?
             (string-append "["
                            (arm-register-name rb)
                            (if (fx= offset 0)
                                ""
                                (string-append ",#"
                                               (number->string offset)))
                            (if write-back? "]!" "]"))
             (string-append "["
                            (arm-register-name rb)
                            "], #"
                            (number->string offset))))))

  (assert (and (arm-reg? rd)
               (arm-reg? rb))
          "invalid operands")

  (let* ((d (arm-reg-field rd))
         (b (arm-reg-field rb)))

    (if (arm-thumb-mode? cgc)

        (begin

          (assert (eqv? condition (arm-cond-al))
                  "thumb instructions are unconditionnal")

          (cond ((and (or (eqv? rb (arm-sp))
                          (and (eqv? rb (arm-pc))
                               load?))
                      (fx<= d 7)
                      (fx>= offset 0)
                      (fx<= offset 1023)
                      (not byte?)
                      pre?
                      (not write-back?))

                 (assert (fx= 0 (fxmodulo offset 4))
                         "offset must be a multiple of 4")

                 (asm-16-le cgc
                            (fx+ (fxquotient offset 4)
                                 (fxarithmetic-shift-left d 8)
                                 (if load? #x0800 0)
                                 (if (eqv? rb (arm-sp))
                                     #x9000
                                     #x4000)))

                 (listing #f))

                ((and (fx<= d 7)
                      (fx<= b 7)
                      (fx>= offset 0)
                      (fx<= offset (if byte? 31 127))
                      pre?
                      (not write-back?))

                 (assert (or byte? (fx= 0 (fxmodulo offset 4)))
                         "offset must be a multiple of 4")

                 (asm-16-le cgc
                            (fx+ d
                                 (fxarithmetic-shift-left b 3)
                                 (fxarithmetic-shift-left
                                  (if byte? offset (fxquotient offset 4))
                                  6)
                                 (if load? #x0800 0)
                                 (if byte? #x1000 0)
                                 #x6000))

                 (listing #f))

                ((and (eqv? rb (arm-pc))
                      load?
                      pre?
                      (not write-back?))

                 (let ((o (fxabs offset)))

                   (assert (fx<= o 4095)
                           "absolute offset must fit in 12 bits")

                   (asm-16-le cgc
                              (fx+ (if byte?           0 #x0040)
                                   (if (fx>= offset 0) #x0080 0)
                                   #xf81f))

                   (asm-16-le cgc
                              (fx+ o
                                   (fxarithmetic-shift-left d 12)))

                   (listing #t)))

                ((and (fx>= offset 0)
                      pre?
                      (not write-back?))

                 (assert (fx<= offset 4095)
                         "offset must fit in 12 bits")

                 (asm-16-le cgc
                            (fx+ b
                                 (if load? #x0010 0)
                                 (if byte? 0 #x0040)
                                 #xf880))

                 (asm-16-le cgc
                            (fx+ offset
                                 (fxarithmetic-shift-left d 12)))

                 (listing #t))

                (else

                 (let ((o (fxabs offset)))

                   (assert (fx<= o 255)
                           "absolute offset must fit in 8 bits")

                   (asm-16-le cgc
                              (fx+ b
                                   (if load? #x0010 0)
                                   (if byte? 0 #x0040)
                                   #xf800))

                   (asm-16-le cgc
                              (fx+ o
                                   (if write-back?     #x0100 0)
                                   (if (fx>= offset 0) #x0200 0)
                                   (if pre?            #x0400 0)
                                   #x0800
                                   (fxarithmetic-shift-left d 12)))

                   (listing #f)))))

        (begin

          (let ((o (fxabs offset)))

            (assert (fx<= o 4095)
                  "absolute offset must fit in 12 bits")

            (asm-16-le cgc
                       (fx+ o
                            (fxarithmetic-shift-left d 12)))

            (asm-16-le cgc
                       (fx+ b
                            (if load?         #x10  0)
                            (if write-back?   #x20  0)
                            (if byte?         #x40  0)
                            (if (>= offset 0) #x80  0)
                            (if pre?          #x100 0)
                            #x400
                            (fxarithmetic-shift-left condition 12)))

            (listing #f))))))

;;;----------------------------------------------------------------------------





#|

MUL Rd, Rs                 MULS Rd, Rs, Rd
MVN Rd, Rs                 MVNS Rd, Rs


  (rsb #b0011 rd-rn-opnd2) ;; reverse substract
  (rsc #b0111 rd-rn-opnd2) ;; reverse substract with carry
  (mov #b1101 rd-opnd2   ) ;; move
  (mvn #b1111 rd-opnd2   ) ;; move not
  (mul #b1101 #f         ) ;; multiply


  (and #b0000 rd-rn-opnd2) ;; and
  (eor #b0001 rd-rn-opnd2) ;; exclusive or

  (sub #b0010 rd-rn-opnd2) ;; substract
  (rsb #b0011 rd-rn-opnd2) ;; reverse substract
  (add #b0100 rd-rn-opnd2) ;; add
  (rsc #b0111 rd-rn-opnd2) ;; reverse substract with carry

  (adc #b0101 rd-rn-opnd2) ;; add with carry
  (sbc #b0110 rd-rn-opnd2) ;; substract with carry
  (tst #b1000    rn-opnd2) ;; test
  (teq #b1001    rn-opnd2) ;; test for equal
  (cmp #b1010    rn-opnd2) ;; compare
  (cmn #b1011    rn-opnd2) ;; compare not
  (orr #b1100 rd-rn-opnd2) ;; or
  (mov #b1101 rd-opnd2   ) ;; move
  (bic #b1110 rd-rn-opnd2) ;; bit clear
  (mvn #b1111 rd-opnd2   ) ;; move not
  (lsl #b0010 #f         ) ;; logical shift left
  (lsr #b0011 #f         ) ;; logical shift right
  (asr #b0100 #f         ) ;; arithmetic shift right
  (ror #b0111 #f         ) ;; rotate right
  (neg #b1001 #f         ) ;; negate
  (mul #b1101 #f         ) ;; multiply



AND Rd, Rs                 ANDS Rd, Rd, Rs
EOR Rd, Rs                 EORS Rd, Rd, Rs
ADC Rd, Rs                 ADCS Rd, Rd, Rs
SBC Rd, Rs                 SBCS Rd, Rd, Rs
TST Rd, Rs                 TST  Rd, Rs
NEG Rd, Rs                 RSBS Rd, Rs, #0
CMP Rd, Rs                 CMP  Rd, Rs
CMN Rd, Rs                 CMN  Rd, Rs
ORR Rd, Rs                 ORRS Rd, Rd, Rs
MUL Rd, Rs                 MULS Rd, Rs, Rd
BIC Rd, Rs                 BICS Rd, Rd, Rs
MVN Rd, Rs                 MVNS Rd, Rs
|#

;;;----------------------------------------------------------------------------

(define (arm-data-instr cgc d s opnd condition instr)
  (let ((code
         (cond ((arm-imm-int? opnd)

                (let ((imm12 (arm-imm-int-imm12 opnd)))

                  (assert imm12
                          "immediate operand can't be encoded in 12 bits" opnd)

                  (asm-16-le cgc
                             (fx+ imm12
                                  (fxarithmetic-shift-left d 12)))

                  #x0200))

               (else

                (assert (arm-reg? opnd)
                        "invalid operands")

                (let ((o (arm-reg-field opnd)))

                  (asm-16-le cgc
                             (fx+ o
                                  (fxarithmetic-shift-left d 12)))

                  0)))))

    (asm-16-le cgc
               (fx+ s
                    (fxarithmetic-shift-left instr 4)
                    (fxarithmetic-shift-left condition 12)
                    code))))


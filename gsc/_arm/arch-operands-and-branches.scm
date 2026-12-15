;;;============================================================================

;;; Architecture selection (either arm or thumb).

(define (arm-arch-set! cgc arch)
  (codegen-context-arch-set! cgc arch)
  (if (codegen-context-listing-format cgc)
      (asm-listing
       cgc
       (list #\tab (if (arm-thumb-mode? cgc) ".thumb" ".arm")))))

(define (arm-thumb-mode? cgc)
  (eq? (codegen-context-arch cgc) 'thumb))

(define-macro (arm-assert-arm-mode cgc)
  `(assert (not (arm-thumb-mode? ,cgc))
           "instruction only valid for arm"))

(define-macro (arm-assert-thumb-mode cgc)
  `(assert (arm-thumb-mode? ,cgc)
           "instruction only valid for thumb"))

;;;----------------------------------------------------------------------------

;;; Instruction operands.

(define (arm-imm? x) (pair? x))

(define (arm-imm-int value #!optional (imm12 -1)) (cons value imm12))
(define (arm-imm-int? x) (and (pair? x) (fixnum? (cdr x))))
(define (arm-imm-int-value x) (car x))

(define (arm-imm-int-imm12 x)
  (let ((imm12 (cdr x)))
    (if (fx< imm12 0)
        (arm-imm->imm12 (arm-imm-int-value x))
        imm12)))

(define (arm-imm->imm12 imm)
  (arm-imm32->imm12 (asm-unsigned-lo32 imm)))

(define (arm-imm32->imm12 imm32)
  (let loop ((shift 0))
    (if (fx< shift 32)
        (let ((n
               (bitwise-and
                #xffffffff
                (+ (arithmetic-shift imm32 shift)
                   (arithmetic-shift imm32 (fx- shift 32))))))
          (if (<= n #xff)
              (fx+ n (fxarithmetic-shift-left shift 7))
              (loop (fx+ shift 2))))
        #f))) ;; imm32 can't be encoded as a imm12

(define (arm-imm12->imm32 imm12)
  (let* ((shift (fx* 2 (fxarithmetic-shift-right imm12 8)))
         (lo8 (fxand imm12 #xff)))
    (bitwise-and
     #xffffffff
     (+ (arithmetic-shift lo8 (fx- 32 shift))
        (arithmetic-shift lo8 (fx- shift))))))

#|
(define (thumb-imm32->imm12 imm32)
  (if (<= imm32 #xff)
      imm32
      (let* ((lo16 (bitwise-and imm32 #xffff))
             (hi16 (arithmetic-shift imm32 -16)))

        (define (other)
          (let* ((shift (fx- (integer-length imm32) 8))
                 (bits (arithmetic-shift imm32 (fx- shift))))
            (if (= imm32 (arithmetic-shift bits shift))
                (fx+ (fxarithmetic-shift-left (fx- 32 shift) 7)
                     (fxand bits #x7f))
                #f))) ;; imm32 can't be encoded as a imm12

        (cond ((not (fx= lo16 hi16))
               (other))
              ((fx<= lo16 #xff)
               (fx+ #x100 lo16))
              (else
               (let* ((lo8 (fxand lo16 #xff))
                      (hi8 (fxarithmetic-shift-right lo16 8)))
                 (cond ((fx= 0 lo8)
                        (fx+ #x200 hi8))
                       ((fx= hi8 lo8)
                        (fx+ #x300 lo8))
                       (else
                        (other)))))))))

(define (thumb-imm12->imm32 imm12)
  (let ((hi4 (fxarithmetic-shift-right imm12 8)))
    (if (fx<= hi4 3)

        (let ((lo8 (fxand imm12 #xff)))
          (cond ((fx= hi4 0)
                 lo8)
                ((fx= lo8 0)
                 #f) ;; unpredictable encoding
                (else
                 (* (case hi4
                      ((1)    #x10001)
                      ((2)  #x1000100)
                      (else #x1010101))
                    lo8))))

        (let* ((hi5 (fxarithmetic-shift-right imm12 7))
               (lo7 (fxand imm12 #x7f)))
          (arithmetic-shift
           (arithmetic-shift (fx+ #x80 lo7) 24)
           (fx- 8 hi5))))))
|#

;;;----------------------------------------------------------------------------

;;; Listing generation.

(define (arm-listing cgc mnemonic . opnds)

  (define (opnd-format opnd)
    (cond ((arm-reg? opnd)
           (arm-register-name opnd))
          ((arm-imm? opnd)
           (if (arm-imm-int? opnd)
               (list "#" (arm-imm-int-value opnd))
               (error "unsupported immediate int" opnd)))
          (else
           opnd)))

  (define (instr-format)
    (let ((operands
           (asm-separated-list
            (apply
             append
             (map (lambda (opnd) (if opnd (list (opnd-format opnd)) '()))
                  opnds))
            ", ")))
      (cons #\tab
            (cons mnemonic
                  (if (pair? operands)
                      (cons #\tab
                            operands)
                      '())))))

  (asm-listing cgc (instr-format)))

(define (arm-condition-name* condition)
  (if (eqv? condition (arm-cond-al))
      ""
      (arm-condition-name condition)))

;;;----------------------------------------------------------------------------

;;; ARM pseudo operations.

(define (arm-label cgc label)
  (asm-label cgc label)
  (if (codegen-context-listing-format cgc)
      (asm-listing cgc (list (asm-label-name label) ":"))))

(define (arm-db cgc . elems)
  (arm-data-elems cgc elems 8))

(define (arm-dw cgc . elems)
  (arm-data-elems cgc elems 16))

(define (arm-dd cgc . elems)
  (arm-data-elems cgc elems 32))

(define (arm-dq cgc . elems)
  (arm-data-elems cgc elems 64))

(define (arm-data-elems cgc elems width)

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
                                     ((fx= width 16) ".word")
                                     ((fx= width 32) ".long")
                                     ((fx= width 64) ".quad")
                                     (else (error "unknown data width")))
                               #\tab
                               (asm-separated-list (reverse rev-lst) ","))))
                    (loop1 lim)))))))))

;;;----------------------------------------------------------------------------

;;; ARM instructions: B and BL.

(define (arm-b cgc label #!optional (condition (arm-cond-al)))
  (arm-branch cgc label condition 'b))

(define (arm-bl cgc label #!optional (condition (arm-cond-al)))
  (arm-branch cgc label condition 'bl))

(define (arm-branch cgc label condition kind)

  (define (label-dist label self offset)
    (fx- (asm-label-pos label) (fx+ self offset)))

  (define (listing cgc kind condition label)
    (if (codegen-context-listing-format cgc)
        (arm-listing
         cgc
         (list kind
               (arm-condition-name* condition))
         (asm-label-name label))))

  (define (thumb-branch-and-link cgc label offs)

    (assert (and (fx>= offs -2097152)
                 (fx<= offs 2097151))
            "branch label too far")

    (asm-16-le cgc
               (fx+ #xf000
                    (fxand (fxarithmetic-shift-right offs 11)
                           #x7ff)))
    (asm-16-le cgc
               (fx+ #xf800
                    (fxand offs #x7ff)))

    (listing cgc 'bl (arm-cond-al) label))

  (if (arm-thumb-mode? cgc)

      (if (eqv? condition (arm-cond-al))

          (asm-at-assembly

           cgc

           (lambda (cgc self)
             (if (eq? kind 'b)
                 (let ((dist (label-dist label self 4)))
                   (if (and (fx>= dist -2048)
                            (fx<= dist 2047))
                       2
                       6))
                 4))
           (lambda (cgc self)
             (let* ((dist (label-dist label self 4))
                    (offs (fxarithmetic-shift-right dist 1)))

               (assert (fx= (fx* 2 offs) dist)
                       "branch address not a multiple of 2")

               (cond ((and (eq? kind 'b)
                           (fx>= offs -1024)
                           (fx<= offs 1023))

                      (asm-16-le cgc
                                 (fx+ #xe000
                                      (fxand offs #x7ff)))

                      (listing cgc kind condition label))

                     (else

                      ;; When the instruction is an unconditional branch
                      ;; and the branch distance doesn't fit in 11 bits,
                      ;; then a branch and link instruction is substituted.
                      ;; For this reason the content of the link
                      ;; register should be considered undefined after
                      ;; an unconditional branch instruction.

                      (thumb-branch-and-link cgc label offs))))))

          (asm-at-assembly

           cgc

           (lambda (cgc self)
             (if (eq? kind 'b)
                 (let ((dist (label-dist label self 4)))
                   (cond ((and (fx>= dist -256)
                               (fx<= dist 255))
                          2)
                         ((and (fx>= dist -2046) ;; -2048 + 2
                               (fx<= dist 2049)) ;;  2047 + 2
                          4)
                         (else
                          6)))
                 6))
           (lambda (cgc self)
             (let* ((dist (label-dist label self 4))
                    (offs (fxarithmetic-shift-right dist 1)))

               (assert (fx= (fx* 2 offs) dist)
                       "branch address not a multiple of 2")

               (cond ((and (eq? kind 'b)
                           (fx>= offs -128)
                           (fx<= offs 127))

                      (asm-16-le cgc
                                 (fx+ #xd000
                                      (fxarithmetic-shift-left condition 8)
                                      (fxand offs #xff)))

                      (listing cgc kind condition label))

                     ((and (eq? kind 'b)
                           (fx>= dist -2046) ;; -2048 + 2
                           (fx<= dist 2049)) ;;  2047 + 2

                      ;; conditional branch on inverse condition to skip
                      ;; the unconditional branch that follows

                      (let ((inv-cond (fxxor condition 1)))

                        (asm-16-le cgc
                                   (fx+ #xd000
                                        (fxarithmetic-shift-left
                                         inv-cond
                                         8)
                                        0)) ;; (distance - 2) / 2

                        (listing cgc kind inv-cond (asm-make-label cgc ".+4")))

                      ;; unconditional branch to label

                      (asm-16-le cgc
                                 (fx+ #xe000
                                      (fxand (fx- offs 1) #x7ff)))

                      (listing cgc kind (arm-cond-al) label))

                     (else

                      ;; When the instruction is a conditional branch
                      ;; and the branch distance doesn't fit in 11 bits,
                      ;; then a branch and link instruction is substituted.
                      ;; For this reason the content of the link
                      ;; register should be considered undefined after
                      ;; a conditional branch instruction.

                      ;; conditional branch on inverse condition to skip
                      ;; the branch and link that follows

                      (let ((inv-cond (fxxor condition 1)))

                        (asm-16-le cgc
                                   (fx+ #xd000
                                        (fxarithmetic-shift-left
                                         inv-cond
                                         8)
                                        1)) ;; (distance - 2) / 2

                        (listing cgc kind inv-cond (asm-make-label cgc ".+6")))

                      ;; branch and link to label

                      (thumb-branch-and-link cgc label (fx- offs 1))))))))

      (asm-at-assembly

       cgc

       (lambda (cgc self)
         4)
       (lambda (cgc self)
         (let* ((dist (label-dist label self 8))
                (offs (fxarithmetic-shift-right dist 2)))

           (assert (fx= (fx* 4 offs) dist)
                   "branch address not a multiple of 4")

           (assert (and (fx>= dist -33554432)
                        (fx<= dist 33554431))
                   "branch label too far")

           (asm-16-le cgc
                      offs)
           (asm-16-le cgc
                      (fx+ (fxarithmetic-shift-left condition 12)
                           (fxand (fxarithmetic-shift-right offs 16) #xff)
                           (if (eq? kind 'b) #x0a00 #x0b00)))

           (listing cgc kind condition label))))))

;;;----------------------------------------------------------------------------

;;; ARM instruction: BX.

(define (arm-bx cgc rn #!optional (condition (arm-cond-al)))

  (assert (arm-reg? rn)
          "invalid operands")

  (let ((n (arm-reg-field rn)))

    (if (arm-thumb-mode? cgc)

        (begin

          (assert (eqv? condition (arm-cond-al))
                  "thumb instructions are unconditionnal")

          (asm-16-le cgc
                     (fx+ (fxarithmetic-shift-left n 3)
                          #x4700)))

        (begin
          (asm-16-le cgc
                     (fx+ n
                          #xff10))
          (asm-16-le cgc
                     (fx+ (fxarithmetic-shift-left condition 12)
                          #x012f)))))

  (if (codegen-context-listing-format cgc)
      (arm-listing
       cgc
       (list "bx"
             (arm-condition-name* condition))
       rn)))


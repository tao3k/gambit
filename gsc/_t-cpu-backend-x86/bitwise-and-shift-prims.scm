(define x86-prim-**fxif
  (const-nargs-prim 3 0 '((reg mem))
    (lambda (cgc result-action args arg1 arg2 arg3)
      (let ((width (get-word-width-bits cgc))
            (x86-arg1 (make-x86-opnd arg1))
            (x86-arg2 (make-x86-opnd arg2))
            (x86-arg3 (make-x86-opnd arg3)))
        (x86-and cgc x86-arg2 x86-arg1)
        (x86-not cgc x86-arg1)
        (x86-and cgc x86-arg1 x86-arg3)
        (x86-or  cgc x86-arg1 x86-arg2)
        (am-return-opnd cgc result-action arg1)))))

(define x86-prim-**fxmin
  (foldl-prim
    (lambda (cgc . args)
      (am-compare-move cgc
        (mk-test (condition-lesser #f #t) (car args) (cadr args))
        (make-x86-opnd (car args))
        (make-x86-opnd (car args))
        (make-x86-opnd (cadr args))
        (get-word-width-bits cgc)))
    allowed-opnds: '(reg mem)
    allowed-opnds-accum: '(reg mem)
    start-value: 'none
    start-value-null?: #f
    reduce-1: am-mov
    commutative: #t))

(define x86-prim-**fxmax
  (foldl-prim
    (lambda (cgc . args)
      (am-compare-move cgc
        (mk-test (condition-greater #f #t) (car args) (cadr args))
        (make-x86-opnd (car args))
        (make-x86-opnd (car args))
        (make-x86-opnd (cadr args))
        (get-word-width-bits cgc)))
    allowed-opnds: '(reg mem)
    allowed-opnds-accum: '(reg mem)
    start-value: 'none
    start-value-null?: #f
    reduce-1: am-mov
    commutative: #t))

(define x86-prim-**fxabs
  (const-nargs-prim 1 1 '((reg mem))
    (lambda (cgc result-action args arg1 tmp1)
      (let ((width (get-word-width-bits cgc))
            (x86-arg1 (make-x86-opnd arg1))
            (x86-tmp1 (make-x86-opnd tmp1)))
        (am-mov cgc tmp1 arg1)
        (x86-sar cgc x86-tmp1 (x86-imm-int (- width 1)))
        (x86-xor cgc x86-arg1 x86-tmp1)
        (am-sub cgc arg1 arg1 tmp1)
        (am-return-opnd cgc result-action arg1)))))

(define (x86-prim-**fxsquare wrap?)
  (const-nargs-prim 1 0 '((reg mem))
    (lambda (cgc result-action args arg1)
      (let ((x86-arg1 (make-x86-opnd arg1))
            (odd-tag? (fxodd? type-tag-bits)))
        ((if wrap? x86-shr x86-sar) cgc
          x86-arg1
          (x86-imm-int (if odd-tag? type-tag-bits (/ type-tag-bits 2))))
        (am-mul cgc arg1 arg1 arg1)
        (if odd-tag?
            (x86-shl cgc x86-arg1 (x86-imm-int type-tag-bits)))
        (am-return-opnd cgc result-action arg1)))))

(define x86-prim-**fxsquare?
  (const-nargs-prim 1 0 '((reg mem))
    (lambda (cgc result-action args arg1)
      (let ((x86-arg1 (make-x86-opnd arg1))
            (odd-tag? (fxodd? type-tag-bits)))
        (x86-sar cgc x86-arg1 (x86-imm-int (if odd-tag? type-tag-bits (/ type-tag-bits 2))))
        (am-mul cgc arg1 arg1 arg1)
        (am-cond-return cgc result-action
          (lambda (cgc lbl)
            (x86-jo cgc (lbl-opnd-label lbl))
            (if odd-tag?
                (x86-shl cgc x86-arg1 (x86-imm-int type-tag-bits))))
          (lambda (cgc lbl)
            (x86-jo cgc (lbl-opnd-label lbl))
            (if odd-tag?
                (x86-shl cgc x86-arg1 (x86-imm-int type-tag-bits))))
          true-opnd: (int-opnd (imm-encode #f))
          false-opnd: arg1)))))

(define x86-prim-**fxabs?
  (const-nargs-prim 1 1 '((reg mem))
    (lambda (cgc result-action args arg1 tmp1)
      (let ((width (get-word-width-bits cgc))
            (x86-arg1 (make-x86-opnd arg1))
            (x86-tmp1 (make-x86-opnd tmp1)))
        (am-mov cgc tmp1 (int-opnd (- (arithmetic-shift 1 (- width 1)))))
        (am-if-eq cgc arg1 tmp1
          (lambda (cgc) (am-return-const cgc result-action #f))
          (lambda (cgc)
            (am-mov cgc tmp1 arg1)
            (x86-sar cgc x86-tmp1 (x86-imm-int (- width 1)))
            (x86-xor cgc x86-arg1 x86-tmp1)
            (am-sub cgc arg1 arg1 tmp1)
            (am-return-opnd cgc result-action arg1)))))))

(define x86-prim-**fxbit-count ; XXX
  (const-nargs-prim 1 1 '((reg))
    (lambda (cgc result-action args arg1 tmp1)
      (let ((width (get-word-width-bits cgc))
            (x86-arg1 (make-x86-opnd arg1))
            (x86-tmp1 (make-x86-opnd tmp1)))
        (am-mov cgc tmp1 arg1)
        (x86-sar cgc x86-tmp1 (x86-imm-int (- width 1)))
        (x86-xor cgc x86-arg1 x86-tmp1)
        (x86-and cgc x86-arg1 (x86-imm-int (imm-encode -1))) ; XXX x86 sar at beginning instead?
        (x86-popcnt cgc x86-arg1 x86-arg1)
        (x86-shl cgc x86-arg1 (x86-imm-int type-tag-bits))))))

(define x86-prim-**fxfirst-set-bit
  (const-nargs-prim 1 1 '((reg))
    (lambda (cgc result-action args arg1 tmp1)
      (let ((width (get-word-width-bits cgc))
            (x86-arg1 (make-x86-opnd arg1))
            (x86-tmp1 (make-x86-opnd tmp1)))
        (am-if-eq cgc arg1 (int-opnd (imm-encode 0))
          (lambda (cgc)
            (am-return-const cgc result-action -1))
          (lambda (cgc)
            (x86-sar cgc x86-arg1 (x86-imm-int type-tag-bits))
            (am-mov cgc tmp1 arg1)
            (x86-neg cgc x86-tmp1)
            (x86-and cgc x86-arg1 x86-tmp1)
            (x86-lzcnt cgc x86-arg1 x86-arg1)
            (x86-shl cgc x86-arg1 (x86-imm-int type-tag-bits)))
          #f width)))))

(define (x86-prim-**fxlength) ; XXX
  (define (rounding cgc arg tmp shamt) ; XXX
    (x86-mov cgc tmp arg)
    (x86-sar cgc tmp (x86-imm-int shamt))
    (x86-or cgc arg tmp))

  (const-nargs-prim 1 1 '((reg))
    (lambda (cgc result-action args arg1 tmp1)
      (let ((width (get-word-width-bits cgc))
            (x86-arg1 (make-x86-opnd arg1))
            (x86-tmp1 (make-x86-opnd tmp1)))
        (x86-sar cgc x86-arg1 (x86-imm-int type-tag-bits)) ; Remove tag
        ; Negate if negative
        (am-mov cgc tmp1 arg1)
        (x86-sar cgc x86-tmp1 (x86-imm-int (- width 1)))
        (x86-xor cgc x86-arg1 x86-tmp1)
        ; Round down to power of two
        (for-each
          (lambda (shamt) (rounding cgc x86-arg1 x86-tmp1 shamt))
          '(1 2 4 8 16))
        (if (> width 32)
          (rounding cgc x86-arg1 x86-tmp1 32))
        ; Count number of bits
        (x86-popcnt cgc x86-arg1 x86-arg1)
        (x86-shl cgc x86-arg1 (x86-imm-int type-tag-bits))))))

(define x86-prim-**fxbit-set?
  (const-nargs-prim 2 0 '((reg))
    (lambda (cgc result-action args arg1 arg2)
      (let ((x86-arg1 (make-x86-opnd arg1))
            (x86-arg2 (make-x86-opnd arg2)))
        (x86-sar cgc x86-arg1 (x86-imm-int type-tag-bits))
        (x86-sar cgc x86-arg2 (x86-imm-int type-tag-bits))
        (x86-bt cgc x86-arg2 x86-arg1)
        (am-cond-return cgc result-action
          (lambda (cgc lbl) (x86-jb cgc (lbl-opnd-label lbl)))
          (lambda (cgc lbl) (x86-jb cgc (lbl-opnd-label lbl)))
          true-opnd:  (int-opnd (imm-encode #t))
          false-opnd: (int-opnd (imm-encode #f)))))))

(define (x86-compare-prim condition)
  (foldl-compare-prim
    (lambda (cgc opnd1 opnd2 true-label false-label)
      (if (and true-label
               (or (eq? (vector-ref (lbl-opnd-label true-label) 2) 'if-true)
                   (eq? (vector-ref (lbl-opnd-label true-label) 2) 'continue-label)))
          (set! true-label #f))

      (am-compare-jump cgc
        (mk-test condition opnd1 opnd2)
        false-label true-label
        (get-word-width-bits cgc)))
    allowed-opnds1: '(reg mem)
    allowed-opnds2: '(reg int)))

(define x86-prim-**<  (x86-compare-prim (condition-greater #t #t)))
(define x86-prim-**<= (x86-compare-prim (condition-greater #f #t)))
(define x86-prim-**>  (x86-compare-prim (condition-lesser #t #t)))
(define x86-prim-**>= (x86-compare-prim (condition-lesser #f #t)))
(define x86-prim-**=  (x86-compare-prim condition-not-equal))

(define (x86-prim-**integer-char to?)
  (const-nargs-prim 1 0 '((reg mem))
    (lambda (cgc result-action args arg1)
      (let ((x86-arg1 (make-x86-opnd arg1)))
        (x86-and cgc x86-arg1 (x86-imm-int (fxnot type-tag-mask)))
        (if to? (am-add cgc arg1 arg1 (int-opnd (type-tag 'special))))
        (am-return-opnd cgc result-action arg1)))))

(define (x86-prim-**fxparity? parity)
  (const-nargs-prim 1 0 '((reg))
    (lambda (cgc result-action args arg1)
      (let ((width (get-word-width-bits cgc))
            (x86-opnd (make-x86-opnd arg1)))
        (x86-test cgc x86-opnd (x86-imm-int (imm-encode 1)))
        (am-cond-return cgc result-action
          (lambda (cgc lbl) ((if (eq? parity 'even) x86-je x86-jne) cgc (lbl-opnd-label lbl)))
          (lambda (cgc lbl) ((if (eq? parity 'even) x86-jne x86-je) cgc (lbl-opnd-label lbl)))
          true-opnd:  (int-opnd (imm-encode #t))
          false-opnd: (int-opnd (imm-encode #f)))))))

(define (x86-prim-**fxsign? sign)
  (const-nargs-prim 1 0 '((reg))
    (lambda (cgc result-action args arg1)
      (let ((x86-opnd (make-x86-opnd arg1)))
        (x86-cmp cgc x86-opnd (x86-imm-int (imm-encode 0)))
        (am-cond-return cgc result-action
          (lambda (cgc lbl) ((if (eq? sign 'positive) x86-jg x86-jl) cgc (lbl-opnd-label lbl)))
          (lambda (cgc lbl) ((if (eq? sign 'positive) x86-jle x86-jge) cgc (lbl-opnd-label lbl)))
          true-opnd:  (int-opnd (imm-encode #t))
          false-opnd: (int-opnd (imm-encode #f)))))))

(define x86-prim-**fxshift
  (const-nargs-prim 2 0 '((reg) (int))
    (lambda (cgc result-action args arg1 arg2)
      (let* ((width (get-word-width-bits cgc))
             (fxwidth (fx- width type-tag-bits))
             (shamt (fxarithmetic-shift-right (int-opnd-value arg2) type-tag-bits))
             (x86-arg1 (make-x86-opnd arg1)))
        (if (fxnegative? shamt)
            (begin
              (x86-sar cgc x86-arg1 (x86-imm-int (fxmin (- shamt) fxwidth)) width)
              (x86-and cgc x86-arg1 (x86-imm-int (fxnot type-tag-mask)) width))
            (x86-shl cgc x86-arg1 (x86-imm-int (fxmin shamt fxwidth)) width))
        (am-return-opnd cgc result-action arg1)))))

(define (x86-prim-**fxshift? wrap?) ; XXX
  (const-nargs-prim 2 1 '((reg) (int) (reg mem))
    (lambda (cgc result-action args arg1 arg2 tmp1)
      (let* ((width (get-word-width-bits cgc))
             (fxwidth (fx- width type-tag-bits))
             (shamt (fxarithmetic-shift-right (int-opnd-value arg2) type-tag-bits))
             (x86-arg1 (make-x86-opnd arg1)))
        (if (fxnegative? shamt)
            (if (< shamt (- fxwidth))
                (am-return-const cgc result-action #f)
                (begin
                  (x86-sar cgc x86-arg1 (x86-imm-int (- shamt)) width)
                  (x86-and cgc x86-arg1 (x86-imm-int (fxnot type-tag-mask)) width)
                  (am-return-opnd cgc result-action arg1)))
            (if (> shamt fxwidth)
                (am-return-const cgc result-action #f)
                (if wrap?
                    (begin
                      (x86-shl cgc x86-arg1 (x86-imm-int shamt) width)
                      (am-return-opnd cgc result-action arg1))
                    (let ((x86-shamt (x86-imm-int shamt)))
                      (am-mov cgc tmp1 arg1)
                      (x86-shl cgc x86-arg1 x86-shamt width)
                      (x86-sar cgc x86-arg1 x86-shamt width)
                      (am-if-eq cgc arg1 tmp1
                        (lambda (cgc)
                          (x86-shl cgc x86-arg1 x86-shamt width)
                          (am-return-opnd cgc result-action arg1))
                        (lambda (cgc) (am-return-const cgc result-action #f))
                        #f width)))))))))

(define (x86-prim-**fxshift-dir dir wrap?)
  (const-nargs-prim 2 0 '((reg) (int))
    (lambda (cgc result-action args arg1 arg2)
      (let* ((width (get-word-width-bits cgc))
             (x86-arg1 (make-x86-opnd arg1))
             (x86-shamt (x86-imm-int
               (modulo (fxarithmetic-shift-right (int-opnd-value arg2) type-tag-bits) 256))))
        (if (eq? dir 'left)
            (x86-shl cgc x86-arg1 x86-shamt width)
            (begin
              ((if wrap? x86-shr x86-sar) cgc x86-arg1 x86-shamt width)
              (x86-and cgc x86-arg1 (x86-imm-int (fxnot type-tag-mask)) width)))
        (am-return-opnd cgc result-action arg1)))))

(define x86-prim-**fxshift-left? ; XXX
  (const-nargs-prim 2 1 '((reg) (int) (reg mem))
    (lambda (cgc result-action args arg1 arg2 tmp1)
      (let* ((width (get-word-width-bits cgc))
             (fxwidth (fx- width type-tag-bits))
             (shamt (fxarithmetic-shift-right (int-opnd-value arg2) type-tag-bits)))
        (if (or (fx< shamt 0) (fx> shamt fxwidth))
            (am-return-const cgc result-action #f)
            (let ((x86-arg1 (make-x86-opnd arg1))
                  (x86-shamt (x86-imm-int shamt)))
              (am-mov cgc tmp1 arg1)
              (x86-shl cgc x86-arg1 x86-shamt width)
              (x86-sar cgc x86-arg1 x86-shamt width)
              (am-if-eq cgc arg1 tmp1
                (lambda (cgc)
                  (x86-shl cgc x86-arg1 x86-shamt width)
                  (am-return-opnd cgc result-action arg1))
                (lambda (cgc) (am-return-const cgc result-action #f))
                #f width)))))))

(define x86-prim-**fxshift-right?
  (const-nargs-prim 2 0 '((reg) (int))
    (lambda (cgc result-action args arg1 arg2)
      (let* ((width (get-word-width-bits cgc))
             (fxwidth (fx- width type-tag-bits))
             (shamt (fxarithmetic-shift-right (int-opnd-value arg2) type-tag-bits)))
        (if (fx< shamt 0)
            (am-return-const cgc result-action #f)
            (let ((x86-arg1 (make-x86-opnd arg1))
                  (x86-shamt (x86-imm-int (fxmin shamt fxwidth))))
              (x86-sar cgc x86-arg1 x86-shamt width)
              (x86-and cgc x86-arg1 (x86-imm-int (fxnot type-tag-mask)) width)
              (am-return-opnd cgc result-action arg1)))))))

(define x86-prim-**fxwrapshift-left? ; XXX
  (const-nargs-prim 2 0 '((reg) (int))
    (lambda (cgc result-action args arg1 arg2)
      (let* ((width (get-word-width-bits cgc))
             (fxwidth (fx- width type-tag-bits))
             (shamt (fxarithmetic-shift-right (int-opnd-value arg2) type-tag-bits)))
        (if (or (fx< shamt 0) (fx> shamt fxwidth))
            (am-return-const cgc result-action #f)
            (let ((x86-arg1 (make-x86-opnd arg1))
                  (x86-shamt (x86-imm-int shamt)))
              (x86-shl cgc x86-arg1 x86-shamt width)
              (am-return-opnd cgc result-action arg1)))))))

(define x86-prim-**fxwrapshift-right? ; XXX
  (const-nargs-prim 2 0 '((reg) (int))
    (lambda (cgc result-action args arg1 arg2)
      (let* ((width (get-word-width-bits cgc))
             (fxwidth (fx- width type-tag-bits))
             (shamt (fxarithmetic-shift-right (int-opnd-value arg2) type-tag-bits)))
        (if (fx< shamt 0)
            (am-return-const cgc result-action #f)
            (let ((x86-arg1 (make-x86-opnd arg1))
                  (x86-shamt (x86-imm-int (fxmin shamt fxwidth))))
              (x86-shr cgc x86-arg1 x86-shamt width)
              (x86-and cgc x86-arg1 (x86-imm-int (fxnot type-tag-mask)) width)
              (am-return-opnd cgc result-action arg1)))))))

(define x86-prim-**cons
  (lambda (cgc result-action args)
    (with-result-opnd cgc result-action args
      allowed-opnds: '(reg)
      fun:
        (lambda (result-reg result-opnd-in-args)
          (let* ((width (get-word-width cgc))
                 (size (* width 3))
                 (offset (+ (type-tag 'pair) (* 2 width))))

            (am-allocate-memory cgc result-reg size offset
              (codegen-context-frame cgc))

            (am-mov cgc
              (mem-opnd result-reg (- offset))
              (int-opnd (+ (subtype-tag 'pair)
                           (arithmetic-shift (* width 2) (fx+ head-type-tag-bits subtype-tag-bits)))) ; XXX
              (get-word-width-bits cgc))

            (am-mov cgc
              (mem-opnd result-reg (- width offset))
              (cadr args)
              (get-word-width-bits cgc))

            (am-mov cgc
              (mem-opnd result-reg (- (* 2 width) offset))
              (car args)
              (get-word-width-bits cgc))

            (am-return-opnd cgc result-action result-reg))))))


(define x86-prim-**fixnum?
  (const-nargs-prim 1 0 '((reg mem))
    (lambda (cgc result-action args arg1)
      (let* ((width (get-word-width-bits cgc))
             (x86-opnd (make-x86-opnd arg1))
             (shrinked-opnd (shrink-x86-opnd x86-opnd width 8)))
        (x86-test cgc
          (car shrinked-opnd)
          (x86-imm-int type-tag-mask)
          (cdr shrinked-opnd))
        (am-cond-return cgc result-action
          (lambda (cgc lbl) (x86-je cgc (lbl-opnd-label lbl)))
          (lambda (cgc lbl) (x86-jne  cgc (lbl-opnd-label lbl)))
          true-opnd: (int-opnd (imm-encode #t))
          false-opnd: (int-opnd (imm-encode #f)))))))

;; Todo: Use cx as and bit-test instruction
(define x86-prim-**pair?
  (const-nargs-prim 1 1 '((reg mem))
    (lambda (cgc result-action args arg1 temp1)
      (let* ((width (get-word-width-bits cgc))
             (x86-arg1 (make-x86-opnd arg1))
             (x86-temp1 (make-x86-opnd temp1))
             (shrinked-temp1 (shrink-x86-opnd x86-temp1 width 8)))
        (am-mov cgc temp1 arg1) ;; Save arg1
        (x86-not cgc temp1)
        (x86-test cgc
          (car shrinked-temp1)
          (x86-imm-int type-tag-mask)
          (cdr shrinked-temp1))
        (am-cond-return cgc result-action
          (lambda (cgc lbl) (x86-je  cgc (lbl-opnd-label lbl)))
          (lambda (cgc lbl) (x86-jne cgc (lbl-opnd-label lbl)))
          true-opnd: (int-opnd (imm-encode #t))
          false-opnd: (int-opnd (imm-encode #f)))))))

(define x86-prim-**special?
  (const-nargs-prim 1 1 '((reg mem))
    (lambda (cgc result-action args arg1 temp1)
      (let* ((width (get-word-width-bits cgc))
             (x86-arg1 (make-x86-opnd arg1))
             (x86-temp1 (make-x86-opnd temp1))
             (shrinked-temp1 (shrink-x86-opnd x86-temp1 width 8)))
        (am-mov cgc temp1 arg1) ;; Save arg1
        (x86-and cgc
          (car shrinked-temp1)
          (x86-imm-int type-tag-mask)
          (cdr shrinked-temp1))
        (x86-cmp cgc
          (car shrinked-temp1)
          (x86-imm-int (type-tag 'special))
          (cdr shrinked-temp1))
        (am-cond-return cgc result-action
          (lambda (cgc lbl) (x86-je  cgc (lbl-opnd-label lbl)))
          (lambda (cgc lbl) (x86-jne cgc (lbl-opnd-label lbl)))
          true-opnd: (int-opnd (imm-encode #t))
          false-opnd: (int-opnd (imm-encode #f)))))))

(define x86-prim-**mem-allocated?
  (const-nargs-prim 1 0 '((reg mem))
    (lambda (cgc result-action args arg1)
      (let* ((width (get-word-width-bits cgc))
             (x86-arg1 (make-x86-opnd arg1))
             (shrinked-temp1 (shrink-x86-opnd x86-arg1 width 8)))
        (x86-test cgc
          (car shrinked-temp1)
          (x86-imm-int (fxand (type-tag 'mem1) (type-tag 'mem2)))
          (cdr shrinked-temp1))
        (am-cond-return cgc result-action
          (lambda (cgc lbl) (x86-jne cgc (lbl-opnd-label lbl)))
          (lambda (cgc lbl) (x86-je  cgc (lbl-opnd-label lbl)))
          true-opnd: (int-opnd (imm-encode #t))
          false-opnd: (int-opnd (imm-encode #f)))))))

(define x86-prim-**char?
  (const-nargs-prim 1 2 '((reg mem))
    (lambda (cgc result-action args arg1 temp1 temp2)
      (let* ((width (get-word-width-bits cgc))
             (x86-temp1 (make-x86-opnd temp1))
             (x86-temp2 (make-x86-opnd temp2))
             (test-int (- (desc-type-tag char-desc) (arithmetic-shift 1 (- width 1)))))
        (am-mov cgc temp1 arg1) ;; Save arg1
        (am-mov cgc temp2 (int-opnd test-int) width)
        (x86-and cgc x86-temp1 x86-temp2 width)
        (x86-cmp cgc x86-temp1 (x86-imm-int (desc-type-tag char-desc)) width)
        (am-cond-return cgc result-action
          (lambda (cgc lbl) (x86-je cgc  (lbl-opnd-label lbl)))
          (lambda (cgc lbl) (x86-jne cgc (lbl-opnd-label lbl)))
          true-opnd: (int-opnd (imm-encode #t))
          false-opnd: (int-opnd (imm-encode #f)))))))

(define (x86-prim-**boolean-or? desc)
  (const-nargs-prim 1 1 any-opnds
    (lambda (cgc result-action args arg1 tmp1)
      (let ((x86-arg1 (make-x86-opnd arg1))
            (x86-tmp1 (make-x86-opnd tmp1))
            (test-int (+ ((imm-encoder desc)) (- type-tag-mask (desc-type-tag desc)))))
        (am-mov cgc tmp1 arg1)
        (x86-and cgc x86-tmp1 (x86-imm-int test-int))
        (am-if-eq cgc tmp1 (int-opnd ((imm-encoder desc)))
          (lambda (cgc) (am-return-const cgc result-action #t))
          (lambda (cgc) (am-return-const cgc result-action #f))
          #f
          (get-word-width-bits cgc))))))

(define x86-prim-**type
  (const-nargs-prim 1 0 '((reg mem))
    (lambda (cgc result-action args arg1)
      (let ((x86-arg1 (make-x86-opnd arg1)))
        (x86-and cgc x86-arg1 (x86-imm-int type-tag-mask))
        (x86-shl cgc x86-arg1 (x86-imm-int type-tag-bits))
        (am-return-opnd cgc result-action arg1)))))

(define x86-prim-**type-cast
  (const-nargs-prim 2 0 '((reg mem))
    (lambda (cgc result-action args arg1 arg2)
      (let ((x86-arg1 (make-x86-opnd arg1))
            (x86-arg2 (make-x86-opnd arg2)))
        (x86-and cgc x86-arg1 (x86-imm-int (fxnot type-tag-mask)))
        (x86-sar cgc x86-arg2 (x86-imm-int type-tag-bits))
        (am-add cgc arg1 arg1 arg2)
        (am-return-opnd cgc result-action arg1)))))

(define x86-prim-**subtype
  (const-nargs-prim 1 0 '((reg mem))
    (lambda (cgc result-action args arg1)
      (let ((x86-arg1 (make-x86-opnd arg1))
            (offset (header-offset 'subtyped (get-word-width cgc))))
        (am-mov cgc arg1 (mem-opnd arg1 offset))
        (x86-and cgc x86-arg1 (x86-imm-int subtype-tag-mask))
        (x86-sar cgc x86-arg1 (x86-imm-int (fx- head-type-tag-bits type-tag-bits)))
        (am-return-opnd cgc result-action arg1)))))

(define x86-prim-**subtype-set!
  (const-nargs-prim 2 1 '((reg mem))
    (lambda (cgc result-action args arg1 arg2 tmp1)
      (let ((x86-arg1 (make-x86-opnd arg1))
            (x86-arg2 (make-x86-opnd arg2))
            (x86-tmp1 (make-x86-opnd tmp1))
            (offset (header-offset 'subtyped (get-word-width cgc))))
        (am-mov cgc tmp1 (mem-opnd arg1 offset)) ; header
        (x86-and cgc x86-tmp1 (x86-imm-int (fxnot subtype-tag-mask)))
        (x86-shl cgc x86-arg2 (x86-imm-int (fx- head-type-tag-bits type-tag-bits)))
        (am-add cgc tmp1 tmp1 arg2)
        (am-mov cgc (mem-opnd arg1 offset) tmp1)
        (am-return-opnd cgc result-action arg1)))))

(define (x86-prim-**type-ref index)
  (const-nargs-prim 1 0 '((reg mem))
    (lambda (cgc result-action args arg1)
      (let* ((x86-arg1 (make-x86-opnd arg1))
             (width (get-word-width cgc))
             (offset (+ (body-offset 'subtyped width)
                        (fxarithmetic-shift index (fx- (fxlength width) 1)))))
        (am-return-opnd cgc result-action (opnd-with-offset arg1 offset))))))

(define x86-prim-**subtyped?
  (const-nargs-prim 1 1 '((reg mem))
    (lambda (cgc result-action args arg1 tmp1)
      (let ((x86-tmp1 (make-x86-opnd tmp1)))
        (am-mov cgc tmp1 arg1)
        (x86-and cgc x86-tmp1 (x86-imm-int type-tag-mask))
        (x86-cmp cgc x86-tmp1 (x86-imm-int (type-tag 'subtyped)))
        (am-cond-return cgc result-action
          (lambda (cgc lbl) (x86-je cgc (lbl-opnd-label lbl)))
          (lambda (cgc lbl) (x86-jne cgc (lbl-opnd-label lbl)))
          true-opnd:  (int-opnd (imm-encode #t))
          false-opnd: (int-opnd (imm-encode #f)))))))

(define (x86-prim-**subtype? subtype-desc) ; XXX
  (const-nargs-prim 1 1 '((reg mem))
    (lambda (cgc result-action args arg1 tmp1)
      (let ((width (get-word-width cgc))
            (x86-tmp1 (make-x86-opnd tmp1)))
        (am-mov cgc tmp1 arg1)
        (x86-and cgc x86-tmp1 (x86-imm-int type-tag-mask))
        (x86-cmp cgc x86-tmp1 (x86-imm-int (type-tag 'subtyped)))
        (am-cond-return cgc result-action
          (lambda (cgc lbl)
            (x86-jne cgc (lbl-opnd-label lbl))
            (am-mov cgc tmp1 arg1)
            (am-mov cgc tmp1 (opnd-with-offset tmp1 (header-offset 'subtyped width))) ; XXX
            (x86-and cgc x86-tmp1 (x86-imm-int subtype-tag-mask))
            (x86-cmp cgc x86-tmp1 (x86-imm-int (ref-subtype-tag subtype-desc)))
            (x86-jne cgc (lbl-opnd-label lbl)))
          (lambda (cgc lbl)
            (x86-jne cgc (lbl-opnd-label lbl))
            (am-mov cgc tmp1 arg1)
            (am-mov cgc tmp1 (opnd-with-offset tmp1 (header-offset 'subtyped width))) ; XXX
            (x86-and cgc x86-tmp1 (x86-imm-int subtype-tag-mask))
            (x86-cmp cgc x86-tmp1 (x86-imm-int (ref-subtype-tag subtype-desc)))
            (x86-jne cgc (lbl-opnd-label lbl)))
          true-opnd:  (int-opnd (imm-encode #f))
          false-opnd: (int-opnd (imm-encode #t)))))))

(define (x86-prim-**subtyped.subtype? subtype-desc) ; XXX
  (const-nargs-prim 1 0 '((reg mem))
    (lambda (cgc result-action args arg1)
      (let ((x86-arg1 (make-x86-opnd arg1))
            (offset (header-offset 'subtyped (get-word-width cgc))))
        (am-mov cgc arg1 (mem-opnd arg1 offset))
        (x86-and cgc x86-arg1 (x86-imm-int subtype-tag-mask))
        (am-if-eq cgc arg1 (int-opnd (ref-subtype-tag subtype-desc))
          (lambda (cgc) (am-return-const cgc result-action #t))
          (lambda (cgc) (am-return-const cgc result-action #f))
          #f
          (get-word-width-bits cgc))))))

(define (x86-prim-**cpx-part imag?)
  (const-nargs-prim 1 1 '((reg mem))
    (lambda (cgc result-action args arg1 tmp1)
      (let* ((width (get-word-width cgc))
             (body-offset (+ (body-offset 'subtyped width) (if imag? width 0)))
             (header-offset (header-offset 'subtyped width))
             (x86-tmp1 (make-x86-opnd tmp1)))
        (am-mov cgc tmp1 arg1)
        (x86-and cgc x86-tmp1 (x86-imm-int type-tag-mask))
        (x86-cmp cgc x86-tmp1 (x86-imm-int (type-tag 'subtyped)))
        (am-cond-return cgc result-action
          (lambda (cgc lbl)
            (x86-jne cgc (lbl-opnd-label lbl))
            (am-mov cgc tmp1 arg1)
            (am-mov cgc tmp1 (opnd-with-offset tmp1 header-offset))
            (x86-and cgc x86-tmp1 (x86-imm-int subtype-tag-mask))
            (x86-cmp cgc x86-tmp1 (x86-imm-int (subtype-tag 'cpxnum)))
            (x86-jne cgc (lbl-opnd-label lbl)))
          (lambda (cgc lbl)
            (x86-jne cgc (lbl-opnd-label lbl))
            (am-mov cgc tmp1 arg1)
            (am-mov cgc tmp1 (opnd-with-offset tmp1 header-offset))
            (x86-and cgc x86-tmp1 (x86-imm-int subtype-tag-mask))
            (x86-cmp cgc x86-tmp1 (x86-imm-int (subtype-tag 'cpxnum)))
            (x86-jne cgc (lbl-opnd-label lbl)))
          true-opnd:  (if imag? (int-opnd (imm-encode 0)) arg1)
          false-opnd: (mem-opnd arg1 body-offset))))))

(define (x86-prim-**fx+ wrap?)
  (foldl-prim
    (make-function-x86-opnds x86-add)
    allowed-opnds: (if wrap? '(reg mem) '(reg mem int))
    allowed-opnds-accum: '(reg mem)
    start-value: 0
    start-value-null?: #t
    reduce-1: am-mov
    commutative: #t))

(define x86-prim-**fx+?
  (lambda (cgc result-action args)
    (with-result-opnd cgc result-action args
      allowed-opnds: '(reg)
      fun:
      (lambda (result-reg result-opnd-in-args)
        (am-add cgc result-reg (car args) (cadr args))
        (am-cond-return cgc result-action
          (lambda (cgc lbl) (x86-jno cgc (lbl-opnd-label lbl)))
          (lambda (cgc lbl) (x86-jo  cgc (lbl-opnd-label lbl)))
          true-opnd: result-reg
          false-opnd: (int-opnd (imm-encode #f)))))))

(define (x86-prim-**fx- wrap?)
  (foldl-prim
    (make-function-x86-opnds x86-sub)
    allowed-opnds: (if wrap? '(reg mem) '(reg mem int))
    allowed-opnds-accum: '(reg mem)
    reduce-1: (lambda (cgc dst opnd)
                (am-mov cgc dst opnd)
                (x86-neg cgc (make-x86-opnd dst)))
    commutative: #f))

(define x86-prim-**fx-?
  (lambda (cgc result-action args)
    (with-result-opnd cgc result-action args
      allowed-opnds: '(reg)
      fun:
      (lambda (result-reg result-opnd-in-args)
        (let* ((1-opnd? (null? (cdr args)))
               (opnd1 (if 1-opnd? (int-opnd 0) (car args)))
               (opnd2 (if 1-opnd? (car args) (cadr args))))
          (am-sub cgc result-reg opnd1 opnd2)
          (am-cond-return cgc result-action
            (lambda (cgc lbl) (x86-jno cgc (lbl-opnd-label lbl)))
            (lambda (cgc lbl) (x86-jo  cgc (lbl-opnd-label lbl)))
            true-opnd: result-reg
            false-opnd: (int-opnd (imm-encode #f))))))))

(define (x86-prim-**fx* wrap?)
  (foldl-prim
    (lambda (cgc . args)
      ((if wrap? x86-shr x86-sar) cgc (make-x86-opnd (car args)) (x86-imm-int type-tag-bits))
      (apply am-mul (cons cgc (cons (car args) args))))
    allowed-opnds: (if wrap? '(reg mem) '(reg mem imm))
    allowed-opnds-accum: '(reg mem)
    start-value: 1
    start-value-null?: #t
    reduce-1: am-mov
    commutative: #t))

(define (x86-prim-**fx/ wrap?)
  (const-nargs-prim 2 1 '((int) (int) (reg)) ; XXX
    (lambda (cgc result-action args arg1 arg2 tmp1)
      (let ((width (fxmax (fxlength (int-opnd-value arg1))
                          (fxlength (int-opnd-value arg2)))))
        (if (and wrap? (= (int-opnd-value arg2) (imm-encode -1)))
            (begin
              (am-mov cgc tmp1 arg1)
              (x86-neg cgc (make-x86-opnd tmp1)))
            (begin
              (am-mov cgc tmp1 arg2) ; XXX width
              (am-div cgc tmp1 arg1 tmp1 (cond ((fx> width 32) 64)
                                               ((fx> width 16) 32)
                                               ((fx> width 8) 16)
                                               (else 8)))
              (x86-shl cgc (make-x86-opnd tmp1) (x86-imm-int type-tag-bits))))
        (am-return-opnd cgc result-action tmp1)))))

(define x86-prim-**fx%
  (const-nargs-prim 2 1 '((int) (int) (reg)) ; XXX
    (lambda (cgc result-action args arg1 arg2 tmp1)
      (let ((width (fxmax (fxlength (int-opnd-value arg1))
                          (fxlength (int-opnd-value arg2)))))
        (am-mov cgc tmp1 arg2) ; XXX width
        (am-div cgc tmp1 arg1 tmp1 (cond ((fx> width 32) 64)
                                         ((fx> width 16) 32)
                                         ((fx> width 8) 16)
                                         (else 8)) #t)
        (am-return-opnd cgc result-action tmp1)))))

(define x86-prim-**fx*?
  (const-nargs-prim 2 0 '((reg mem))
    (lambda (cgc result-action args arg1 arg2)
      (let ((x86-arg1 (make-x86-opnd arg1))
            (x86-arg2 (make-x86-opnd arg2)))
        (x86-sar cgc x86-arg1 (x86-imm-int type-tag-bits))
        (am-mul cgc arg1 arg1 arg2)
        (am-cond-return cgc result-action
          (lambda (cgc lbl) (x86-jno cgc (lbl-opnd-label lbl)))
          (lambda (cgc lbl) (x86-jo  cgc (lbl-opnd-label lbl)))
          true-opnd: arg1
          false-opnd: (int-opnd (imm-encode #f)))))))

(define x86-prim-**fxnot
  (const-nargs-prim 1 0 '((reg))
    (lambda (cgc result-action args arg1)
      (let ((x86-arg1 (make-x86-opnd arg1)))
        (x86-not cgc x86-arg1)
        (x86-and cgc x86-arg1 (x86-imm-int (imm-encode -1)))
        (am-return-opnd cgc result-action arg1)))))

(define x86-prim-**fxand
  (foldl-prim
    (make-function-x86-opnds x86-and)
    allowed-opnds: '(reg mem int)
    allowed-opnds-accum: '(reg mem)
    start-value: -1
    start-value-null?: #t
    reduce-1: am-mov
    commutative: #t))

(define x86-prim-**fxior
  (foldl-prim
    (make-function-x86-opnds x86-or)
    allowed-opnds: '(reg mem int)
    allowed-opnds-accum: '(reg mem)
    start-value: 0
    start-value-null?: #t
    reduce-1: am-mov
    commutative: #t))

(define x86-prim-**fxxor
  (foldl-prim
    (make-function-x86-opnds x86-xor)
    allowed-opnds: '(reg mem int)
    allowed-opnds-accum: '(reg mem)
    start-value: 0
    start-value-null?: #t
    reduce-1: am-mov
    commutative: #t))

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


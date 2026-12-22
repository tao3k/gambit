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

(define (x86-prim-**make-uninterned desc)
  (const-nargs-prim 2 1 '((reg mem int) (reg))
    (lambda (cgc result-action args arg1 arg2 tmp1)
      (let* ((width (get-word-width cgc))
             (size (* width (+ (ref-size desc) 1)))
             (offset (+ (ref-type-tag desc) (* 2 width)))
             (args (list arg1 arg2 (int-opnd (imm-encode #f)))))

            (am-allocate-memory cgc tmp1 size offset
              (codegen-context-frame cgc))

            (am-mov cgc
              (mem-opnd tmp1 (- offset))
              (int-opnd (+ (head-type-tag 'movable0)
                           (ref-subtype-tag desc)
                           (arithmetic-shift
                             (fx- size width)
                             (fx+ head-type-tag-bits subtype-tag-bits))))
              (* width 8))

            (let loop ((args (if (equal? desc keyword-desc)
                                 args
                                 (append args (list (int-opnd (imm-encode 0))))))
                       (offset (- width offset)))
              (if (not (null? args))
                  (begin
                    (am-mov cgc
                      (mem-opnd tmp1 offset)
                      (car args)
                      (* width 8))
                    (loop (cdr args) (+ offset width)))))

              (am-return-opnd cgc result-action tmp1)))))

;; Doesn't support width not equal to (get-word-width cgc)
;; as am-return-opnd uses the default width
(define (x86-object-dyn-read-prim desc) ; XXX
  (if (imm-desc? desc)
      (compiler-internal-error "Object isn't a reference"))

  (const-nargs-prim 2 0 '((reg) (reg int))
    (lambda (cgc result-action args obj-reg index-opnd)
      (let* ((width (get-word-width cgc))
             (index-shift (- (integer-length width) 1 type-tag-bits))
             (0-offset (body-offset (desc-type desc) width)))

        (if (> 0 index-shift)
            (compiler-internal-error "x86-object-dyn-read-prim - Invalid index-shift"))

        (if (int-opnd? index-opnd)
            (am-return-opnd cgc result-action
              (mem-opnd obj-reg
                (+ (arithmetic-shift (int-opnd-value index-opnd) index-shift) 0-offset)))
            (am-return-opnd cgc result-action
              (mem-opnd obj-reg 0-offset index-opnd index-shift)))))))

;; Doesn't support width not equal to (get-word-width cgc)
(define (x86-object-dyn-set-prim desc) ; XXX
  (if (imm-desc? desc)
      (compiler-internal-error "Object isn't a reference"))

  (const-nargs-prim 3 0 '((reg) (reg int))
    (lambda (cgc result-action args obj-reg index-opnd new-val-opnd)
      (let* ((width (get-word-width cgc))
             (index-shift (- (integer-length width) 1 type-tag-bits))
             (0-offset (body-offset (desc-type desc) width)))

        (if (> 0 index-shift)
            (compiler-internal-error "x86-object-dyn-set-prim - Invalid index-shift"))

        (am-mov cgc
          (if (int-opnd? index-opnd)
              (mem-opnd obj-reg
                (+ (arithmetic-shift (int-opnd-value index-opnd) index-shift) 0-offset))
              (mem-opnd obj-reg 0-offset index-opnd index-shift))
          new-val-opnd
          (* 8 width))
        (am-return-opnd cgc result-action obj-reg)))))

(define x86-prim-**unchecked-structure-ref
  (const-nargs-prim 4 0 '((reg) (reg int))
    (lambda (cgc result-action args arg1 arg2 arg3 arg4)
      (let* ((width (get-word-width cgc))
             (offset (body-offset 'subtyped width))
             (shamt (fx- (fxlength width) 1 type-tag-bits)))
        (am-return-opnd cgc result-action
          (if (int-opnd? arg2)
              (mem-opnd arg1 (fx+ offset (fxarithmetic-shift (int-opnd-value arg2) shamt)))
              (mem-opnd arg1 offset arg2 shamt)))))))

(define x86-prim-**unchecked-structure-set!
  (const-nargs-prim 5 0 '((reg) (reg int))
    (lambda (cgc result-action args arg1 arg2 arg3 arg4 arg5)
      (let* ((width (get-word-width cgc))
             (offset (body-offset 'subtyped width))
             (shamt (fx- (fxlength width) 1 type-tag-bits)))
        (am-mov cgc
          (if (int-opnd? arg3)
              (mem-opnd arg1 (fx+ offset (fxarithmetic-shift (int-opnd-value arg3) shamt)))
              (mem-opnd arg1 offset arg3 shamt))
          arg2
          (get-word-width-bits cgc))
        (am-return-opnd cgc result-action arg1)))))

(define x86-prim-**structure-type-set!
  (const-nargs-prim 2 0 '((reg) (reg int))
    (lambda (cgc result-action args arg1 arg2)
      (let* ((width (get-word-width cgc))
             (offset (body-offset 'subtyped width)))
        (am-mov cgc (mem-opnd arg1 offset) arg2)
        (am-return-opnd cgc result-action arg1)))))

(define (x86-prim-length #!optional (size #f) (clo? #f))
  (const-nargs-prim 1 0 '((reg))
    (lambda (cgc result-action args arg1)
      (let* ((width (get-word-width cgc))
             (log2-width (fx- (fxlength width) 1))
             (offset (header-offset 'subtyped width))
             (shamt (fx+ head-type-tag-bits subtype-tag-bits (or size log2-width))))
        (am-mov cgc arg1 (mem-opnd arg1 offset))
        (x86-shr cgc arg1 (x86-imm-int shamt))
        (if clo?
          (am-sub cgc arg1 arg1 (int-opnd (get-clo-trampoline-size cgc))))
        (x86-shl cgc arg1 (x86-imm-int type-tag-bits))
        (am-return-opnd cgc result-action arg1)))))

(define (x86-prim-**vector-shrink! size) ; XXX
  (const-nargs-prim 2 0 '((reg))
    (lambda (cgc result-action args arg1 arg2)
      (let* ((width (get-word-width cgc))
             (log2-width (fx- (fxlength width) 1))
             (offset (header-offset 'subtyped width))
             (shamt (fx- (fx+ head-type-tag-bits subtype-tag-bits (or size log2-width)) type-tag-bits))
             (x86-arg2 (make-x86-opnd arg2)))
        (x86-and cgc (make-x86-opnd (mem-opnd arg1 offset)) (x86-imm-int (fxnot length-mask)) (* 8 width))
        (x86-shl cgc x86-arg2 (x86-imm-int shamt))
        (am-add cgc (mem-opnd arg1 offset) (mem-opnd arg1 offset) arg2)
        (am-return-opnd cgc result-action arg1)))))

(define x86-prim-**closure-ref
  (const-nargs-prim 2 0 '((reg))
    (lambda (cgc result-action args arg1 arg2)
      (let* ((width (get-word-width cgc))
             (log2-width (fx- (fxlength width) 1))
             (offset (body-offset 'subtyped width))
             (shamt (fx- log2-width type-tag-bits))) ; XXX
        (am-add cgc arg2 arg2 (int-opnd (imm-encode (get-clo-trampoline-size cgc))))
        (am-return-opnd cgc result-action (mem-opnd arg1 offset arg2 shamt))))))

(define x86-prim-**closure-set!
  (const-nargs-prim 3 0 '((reg))
    (lambda (cgc result-action args arg1 arg2 arg3)
      (let* ((width (get-word-width cgc))
             (log2-width (fx- (fxlength width) 1))
             (offset (body-offset 'subtyped width))
             (shamt (fx- log2-width type-tag-bits))) ; XXX
        (am-add cgc arg2 arg2 (int-opnd (imm-encode (get-clo-trampoline-size cgc))))
        (am-mov cgc (mem-opnd arg1 offset arg2 shamt) arg3)
        (am-return-opnd cgc result-action arg1)))))

(define (x86-prim-field-ref index)
  (const-nargs-prim 1 0 '((reg))
    (lambda (cgc result-action args arg1)
      (let* ((width (get-word-width cgc))
             (offset (+ (body-offset 'subtyped width) (* index width))))
        (am-return-opnd cgc result-action (mem-opnd arg1 offset))))))

(define (x86-prim-field-set index)
  (const-nargs-prim 2 0 '((reg))
    (lambda (cgc result-action args arg1 arg2)
      (let* ((width (get-word-width cgc))
             (offset (+ (body-offset 'subtyped width) (* index width))))
        (am-mov cgc (mem-opnd arg1 offset) arg2)
        (am-return-opnd cgc result-action arg1)))))

(define x86-primitive-table
  (let ((table (make-table test: equal?)))
    (table-set! table '##identity       (make-prim-obj **identity-primitive    1 #t #t))
    (table-set! table '##not            (make-prim-obj **not-primitive         1 #t #t #t))
    (table-set! table '##void           (make-prim-obj **void-primitive        0 #t #t))
    (table-set! table '##eof-object     (make-prim-obj **eof-object-primitive  0 #t #t))
    (table-set! table '##eof-object?    (make-prim-obj **eof-object?-primitive 1 #t #t #t))
    (table-set! table '##eq?            (make-prim-obj **eq?-primitive         2 #t #t #t))
    (table-set! table '##null?          (make-prim-obj **null?-primitive       1 #t #f #t))
    (table-set! table '##fxzero?        (make-prim-obj **fxzero?-primitive     1 #t #t #t))

    (table-set! table '##fixnum?        (make-prim-obj x86-prim-**fixnum?        1 #t #t #t))
    (table-set! table '##special?       (make-prim-obj x86-prim-**special?       1 #t #t #t))
    (table-set! table '##pair?          (make-prim-obj x86-prim-**pair?          1 #t #t #t))
    (table-set! table '##mem-allocated? (make-prim-obj x86-prim-**mem-allocated? 1 #t #t #t))
    (table-set! table '##char?          (make-prim-obj x86-prim-**char?          1 #t #t #t))

    (table-set! table '##boolean?       (make-prim-obj (x86-prim-**boolean-or? tru-desc)  1 #t #t))
    (table-set! table '##false-or-null? (make-prim-obj (x86-prim-**boolean-or? nul-desc)  1 #t #t))
    (table-set! table '##false-or-void? (make-prim-obj (x86-prim-**boolean-or? void-desc) 1 #t #t))

    (table-set! table '##type           (make-prim-obj x86-prim-**type         1 #t #t))
    (table-set! table '##type-cast      (make-prim-obj x86-prim-**type-cast    2 #t #t))
    (table-set! table '##subtype        (make-prim-obj x86-prim-**subtype      1 #t #t))
    (table-set! table '##subtype-set!   (make-prim-obj x86-prim-**subtype-set! 2 #t #t))

    (table-set! table '##type-id        (make-prim-obj (x86-prim-**type-ref 1) 1 #t #t))
    (table-set! table '##type-name      (make-prim-obj (x86-prim-**type-ref 2) 1 #t #t))
    (table-set! table '##type-flags     (make-prim-obj (x86-prim-**type-ref 3) 1 #t #t))
    (table-set! table '##type-super     (make-prim-obj (x86-prim-**type-ref 4) 1 #t #t))
    (table-set! table '##type-fields    (make-prim-obj (x86-prim-**type-ref 5) 1 #t #t))
    (table-set! table '##structure-type (make-prim-obj (x86-prim-**type-ref 0) 1 #t #t))

    (table-set! table '##subtyped?      (make-prim-obj x86-prim-**subtyped? 1 #t #t #t))
    (table-set! table '##vector?        (make-prim-obj (x86-prim-**subtype? vector-desc)       1 #t #t #t))
    (table-set! table '##ratnum?        (make-prim-obj (x86-prim-**subtype? ratnum-desc)       1 #t #t #t))
    (table-set! table '##cpxnum?        (make-prim-obj (x86-prim-**subtype? cpxnum-desc)       1 #t #t #t))
    (table-set! table '##structure?     (make-prim-obj (x86-prim-**subtype? structure-desc)    1 #t #t #t))
    (table-set! table '##meroon?        (make-prim-obj (x86-prim-**subtype? meroon-desc)       1 #t #t #t))
    (table-set! table '##jazz?          (make-prim-obj (x86-prim-**subtype? jazz-desc)         1 #t #t #t))
    (table-set! table '##symbol?        (make-prim-obj (x86-prim-**subtype? symbol-desc)       1 #t #t #t))
    (table-set! table '##keyword?       (make-prim-obj (x86-prim-**subtype? keyword-desc)      1 #t #t #t))
    (table-set! table '##frame?         (make-prim-obj (x86-prim-**subtype? frame-desc)        1 #t #t #t))
    (table-set! table '##continuation?  (make-prim-obj (x86-prim-**subtype? continuation-desc) 1 #t #t #t))
    (table-set! table '##promise?       (make-prim-obj (x86-prim-**subtype? promise-desc)      1 #t #t #t))
    (table-set! table '##procedure?     (make-prim-obj (x86-prim-**subtype? procedure-desc)    1 #t #t #t))
    (table-set! table '##return?        (make-prim-obj (x86-prim-**subtype? return-desc)       1 #t #t #t))
    (table-set! table '##foreign?       (make-prim-obj (x86-prim-**subtype? foreign-desc)      1 #t #t #t))
    (table-set! table '##string?        (make-prim-obj (x86-prim-**subtype? string-desc)       1 #t #t #t))
    (table-set! table '##s8vector?      (make-prim-obj (x86-prim-**subtype? s8vector-desc)     1 #t #t #t))
    (table-set! table '##u8vector?      (make-prim-obj (x86-prim-**subtype? u8vector-desc)     1 #t #t #t))
    (table-set! table '##s16vector?     (make-prim-obj (x86-prim-**subtype? s16vector-desc)    1 #t #t #t))
    (table-set! table '##u16vector?     (make-prim-obj (x86-prim-**subtype? u16vector-desc)    1 #t #t #t))
    (table-set! table '##s32vector?     (make-prim-obj (x86-prim-**subtype? s32vector-desc)    1 #t #t #t))
    (table-set! table '##u32vector?     (make-prim-obj (x86-prim-**subtype? u32vector-desc)    1 #t #t #t))
    (table-set! table '##f32vector?     (make-prim-obj (x86-prim-**subtype? f32vector-desc)    1 #t #t #t))
    (table-set! table '##s64vector?     (make-prim-obj (x86-prim-**subtype? s64vector-desc)    1 #t #t #t))
    (table-set! table '##u64vector?     (make-prim-obj (x86-prim-**subtype? u64vector-desc)    1 #t #t #t))
    (table-set! table '##f64vector?     (make-prim-obj (x86-prim-**subtype? f64vector-desc)    1 #t #t #t))
    (table-set! table '##flonum?        (make-prim-obj (x86-prim-**subtype? flonum-desc)       1 #t #t #t))
    (table-set! table '##bignum?        (make-prim-obj (x86-prim-**subtype? bignum-desc)       1 #t #t #t))

    (table-set! table '##subtyped.bignum? (make-prim-obj (x86-prim-**subtyped.subtype? bignum-desc) 1 #t #t #t))
    (table-set! table '##subtyped.flonum? (make-prim-obj (x86-prim-**subtyped.subtype? flonum-desc) 1 #t #t #t))
    (table-set! table '##subtyped.symbol? (make-prim-obj (x86-prim-**subtyped.subtype? symbol-desc) 1 #t #t #t))
    (table-set! table '##subtyped.vector? (make-prim-obj (x86-prim-**subtyped.subtype? vector-desc) 1 #t #t #t))

    (table-set! table '##fx+            (make-prim-obj (x86-prim-**fx+ #f) 2 #t #f))
    (table-set! table '##fx-            (make-prim-obj (x86-prim-**fx- #f) 2 #t #f))
    (table-set! table '##fx*            (make-prim-obj (x86-prim-**fx* #f) 2 #t #f))
    (table-set! table '##fxquotient     (make-prim-obj (x86-prim-**fx/ #f) 2 #t #f))
    (table-set! table '##fxwrapquotient (make-prim-obj (x86-prim-**fx/ #t) 2 #t #f))
    (table-set! table '##fxremainder    (make-prim-obj x86-prim-**fx%      2 #t #f))

    (table-set! table '##fx+?           (make-prim-obj x86-prim-**fx+? 2 #t #t #t))
    (table-set! table '##fx-?           (make-prim-obj x86-prim-**fx-? 2 #t #t #t))
    (table-set! table '##fx*?           (make-prim-obj x86-prim-**fx*? 2 #t #t #t))

    (table-set! table '##fxwrap+        (make-prim-obj (x86-prim-**fx+ #t) 2 #t #f))
    (table-set! table '##fxwrap-        (make-prim-obj (x86-prim-**fx- #t) 2 #t #f))
    (table-set! table '##fxwrap*        (make-prim-obj (x86-prim-**fx* #t) 2 #t #f))

    (table-set! table '##fx<            (make-prim-obj x86-prim-**<  2 #t #t #t))
    (table-set! table '##fx<=           (make-prim-obj x86-prim-**<= 2 #t #t #t))
    (table-set! table '##fx>            (make-prim-obj x86-prim-**>  2 #t #t #t))
    (table-set! table '##fx>=           (make-prim-obj x86-prim-**>= 2 #t #t #t))
    (table-set! table '##fx=            (make-prim-obj x86-prim-**=  2 #t #t #t))

    (table-set! table '##char<?         (make-prim-obj x86-prim-**<  2 #t #t #t))
    (table-set! table '##char<=?        (make-prim-obj x86-prim-**<= 2 #t #t #t))
    (table-set! table '##char>?         (make-prim-obj x86-prim-**>  2 #t #t #t))
    (table-set! table '##char>=?        (make-prim-obj x86-prim-**>= 2 #t #t #t))
    (table-set! table '##char=?         (make-prim-obj x86-prim-**=  2 #t #t #t))

    (table-set! table '##object-before? (make-prim-obj x86-prim-**<  2 #t #t #t))

    (table-set! table '##char->integer (make-prim-obj (x86-prim-**integer-char #f) 1 #t #t))
    (table-set! table '##integer->char (make-prim-obj (x86-prim-**integer-char #t) 1 #t #t))

    (table-set! table '##fxnot          (make-prim-obj x86-prim-**fxnot 1 #t #t))
    (table-set! table '##fxand          (make-prim-obj x86-prim-**fxand 2 #t #t))
    (table-set! table '##fxior          (make-prim-obj x86-prim-**fxior 2 #t #t))
    (table-set! table '##fxxor          (make-prim-obj x86-prim-**fxxor 2 #t #t))
    (table-set! table '##fxif           (make-prim-obj x86-prim-**fxif  3 #t #t))
    (table-set! table '##fxmin          (make-prim-obj x86-prim-**fxmin 2 #t #t))
    (table-set! table '##fxmax          (make-prim-obj x86-prim-**fxmax 2 #t #t))

    (table-set! table '##fxabs          (make-prim-obj x86-prim-**fxabs         1 #t #t))
    (table-set! table '##fxabs?         (make-prim-obj x86-prim-**fxabs?        1 #t #t #t))
    (table-set! table '##fxwrapabs      (make-prim-obj x86-prim-**fxabs         1 #t #t)) ; XXX
    (table-set! table '##fxsquare       (make-prim-obj (x86-prim-**fxsquare #f) 1 #t #t))
    (table-set! table '##fxwrapsquare   (make-prim-obj (x86-prim-**fxsquare #t) 1 #t #t))
    (table-set! table '##fxsquare?      (make-prim-obj x86-prim-**fxsquare?     1 #t #t #t))

    (table-set! table '##fxbit-count     (make-prim-obj x86-prim-**fxbit-count     1 #t #t))
    (table-set! table '##fxfirst-set-bit (make-prim-obj x86-prim-**fxfirst-set-bit 1 #t #t))
    (table-set! table '##fxlength        (make-prim-obj (x86-prim-**fxlength)      1 #t #t))
    (table-set! table '##fxbit-set?      (make-prim-obj x86-prim-**fxbit-set?      2 #t #t #t))

    (table-set! table '##fxeven?        (make-prim-obj (x86-prim-**fxparity? 'even)    1 #t #t #t))
    (table-set! table '##fxodd?         (make-prim-obj (x86-prim-**fxparity? 'odd)     1 #t #t #t))
    (table-set! table '##fxnegative?    (make-prim-obj (x86-prim-**fxsign? 'negative)  1 #t #t #t))
    (table-set! table '##fxpositive?    (make-prim-obj (x86-prim-**fxsign? 'positive)  1 #t #t #t))

    (table-set! table '##fxarithmetic-shift           (make-prim-obj x86-prim-**fxshift                  2 #t #t))
    (table-set! table '##fxwraparithmetic-shift       (make-prim-obj x86-prim-**fxshift                  2 #t #t))
    (table-set! table '##fxarithmetic-shift?          (make-prim-obj (x86-prim-**fxshift? #f)            2 #t #t #t))
    (table-set! table '##fxwraparithmetic-shift?      (make-prim-obj (x86-prim-**fxshift? #t)            2 #t #t #t))
    (table-set! table '##fxarithmetic-shift-left      (make-prim-obj (x86-prim-**fxshift-dir 'left  #f)  2 #t #t))
    (table-set! table '##fxwraparithmetic-shift-left  (make-prim-obj (x86-prim-**fxshift-dir 'left  #t)  2 #t #t))
    (table-set! table '##fxarithmetic-shift-right     (make-prim-obj (x86-prim-**fxshift-dir 'right #f)  2 #t #t))
    (table-set! table '##fxwraplogical-shift-right    (make-prim-obj (x86-prim-**fxshift-dir 'right #t)  2 #t #t))
    (table-set! table '##fxarithmetic-shift-left?     (make-prim-obj x86-prim-**fxshift-left?            2 #t #t #t))
    (table-set! table '##fxarithmetic-shift-right?    (make-prim-obj x86-prim-**fxshift-right?           2 #t #t #t))
    (table-set! table '##fxwraparithmetic-shift-left? (make-prim-obj x86-prim-**fxwrapshift-left?        2 #t #t #t))
    (table-set! table '##fxwraplogical-shift-right?   (make-prim-obj x86-prim-**fxwrapshift-right?       2 #t #t #t))

    (table-set! table '##real-part      (make-prim-obj (x86-prim-**cpx-part #f) 1 #t #t))
    (table-set! table '##imag-part      (make-prim-obj (x86-prim-**cpx-part #t) 1 #t #t))

    (table-set! table '##car            (make-prim-obj (object-read-prim pair-desc '(a)) 1 #t #f))
    (table-set! table '##cdr            (make-prim-obj (object-read-prim pair-desc '(d)) 1 #t #f))

    (table-set! table '##caar           (make-prim-obj (object-read-prim pair-desc '(a a)) 1 #t #f))
    (table-set! table '##cadr           (make-prim-obj (object-read-prim pair-desc '(a d)) 1 #t #f))
    (table-set! table '##cddr           (make-prim-obj (object-read-prim pair-desc '(d d)) 1 #t #f))
    (table-set! table '##cdar           (make-prim-obj (object-read-prim pair-desc '(d a)) 1 #t #f))

    (table-set! table '##caaar          (make-prim-obj (object-read-prim pair-desc '(a a a)) 1 #t #f))
    (table-set! table '##caadr          (make-prim-obj (object-read-prim pair-desc '(a a d)) 1 #t #f))
    (table-set! table '##cadar          (make-prim-obj (object-read-prim pair-desc '(a d a)) 1 #t #f))
    (table-set! table '##caddr          (make-prim-obj (object-read-prim pair-desc '(a d d)) 1 #t #f))
    (table-set! table '##cdaar          (make-prim-obj (object-read-prim pair-desc '(d a a)) 1 #t #f))
    (table-set! table '##cdadr          (make-prim-obj (object-read-prim pair-desc '(d a d)) 1 #t #f))
    (table-set! table '##cddar          (make-prim-obj (object-read-prim pair-desc '(d d a)) 1 #t #f))
    (table-set! table '##cdddr          (make-prim-obj (object-read-prim pair-desc '(d d d)) 1 #t #f))

    (table-set! table '##caaaar         (make-prim-obj (object-read-prim pair-desc '(a a a a)) 1 #t #f))
    (table-set! table '##cdaaar         (make-prim-obj (object-read-prim pair-desc '(d a a a)) 1 #t #f))
    (table-set! table '##cadaar         (make-prim-obj (object-read-prim pair-desc '(a d a a)) 1 #t #f))
    (table-set! table '##cddaar         (make-prim-obj (object-read-prim pair-desc '(d d a a)) 1 #t #f))
    (table-set! table '##caadar         (make-prim-obj (object-read-prim pair-desc '(a a d a)) 1 #t #f))
    (table-set! table '##cdadar         (make-prim-obj (object-read-prim pair-desc '(d a d a)) 1 #t #f))
    (table-set! table '##caddar         (make-prim-obj (object-read-prim pair-desc '(a d d a)) 1 #t #f))
    (table-set! table '##cdddar         (make-prim-obj (object-read-prim pair-desc '(d d d a)) 1 #t #f))
    (table-set! table '##caaadr         (make-prim-obj (object-read-prim pair-desc '(a a a d)) 1 #t #f))
    (table-set! table '##cdaadr         (make-prim-obj (object-read-prim pair-desc '(d a a d)) 1 #t #f))
    (table-set! table '##cadadr         (make-prim-obj (object-read-prim pair-desc '(a d a d)) 1 #t #f))
    (table-set! table '##cddadr         (make-prim-obj (object-read-prim pair-desc '(d d a d)) 1 #t #f))
    (table-set! table '##caaddr         (make-prim-obj (object-read-prim pair-desc '(a a d d)) 1 #t #f))
    (table-set! table '##cdaddr         (make-prim-obj (object-read-prim pair-desc '(d a d d)) 1 #t #f))
    (table-set! table '##cadddr         (make-prim-obj (object-read-prim pair-desc '(a d d d)) 1 #t #f))
    (table-set! table '##cddddr         (make-prim-obj (object-read-prim pair-desc '(d d d d)) 1 #t #f))

    (table-set! table '##set-car!       (make-prim-obj (object-set-prim pair-desc 2) 2 #t #f))
    (table-set! table '##set-cdr!       (make-prim-obj (object-set-prim pair-desc 1) 2 #t #f))

    (table-set! table '##cons           (make-prim-obj x86-prim-**cons 2 #t #f))

    (table-set! table '##vector-ref     (make-prim-obj (x86-object-dyn-read-prim vector-desc) 2 #t #t))
    (table-set! table '##vector-set!    (make-prim-obj (x86-object-dyn-set-prim vector-desc)  3 #t #f))

    (table-set! table '##values-ref     (make-prim-obj (x86-object-dyn-read-prim boxvalues-desc) 2 #t #t))
    (table-set! table '##values-set!    (make-prim-obj (x86-object-dyn-set-prim boxvalues-desc)  3 #t #f))

    (table-set! table '##closure-ref    (make-prim-obj x86-prim-**closure-ref  2 #t #t))
    (table-set! table '##closure-set!   (make-prim-obj x86-prim-**closure-set! 3 #t #f))

    (table-set! table '##structure-type-set!      (make-prim-obj x86-prim-**structure-type-set!      2 #t #f))
    (table-set! table '##unchecked-structure-ref  (make-prim-obj x86-prim-**unchecked-structure-ref  4 #t #t))
    (table-set! table '##unchecked-structure-set! (make-prim-obj x86-prim-**unchecked-structure-set! 5 #t #f))

    (table-set! table '##vector-length    (make-prim-obj (x86-prim-length) 1 #t #t))
    (table-set! table '##values-length    (make-prim-obj (x86-prim-length) 1 #t #t))
    (table-set! table '##closure-length   (make-prim-obj (x86-prim-length #f #t) 1 #t #t))

    (table-set! table '##u8vector-length  (make-prim-obj (x86-prim-length 0) 1 #t #t))
    (table-set! table '##s8vector-length  (make-prim-obj (x86-prim-length 0) 1 #t #t))
    (table-set! table '##u16vector-length (make-prim-obj (x86-prim-length 1) 1 #t #t))
    (table-set! table '##s16vector-length (make-prim-obj (x86-prim-length 1) 1 #t #t))
    (table-set! table '##u32vector-length (make-prim-obj (x86-prim-length 2) 1 #t #t))
    (table-set! table '##s32vector-length (make-prim-obj (x86-prim-length 2) 1 #t #t))
    (table-set! table '##f32vector-length (make-prim-obj (x86-prim-length 2) 1 #t #t))
    (table-set! table '##u64vector-length (make-prim-obj (x86-prim-length 3) 1 #t #t))
    (table-set! table '##s64vector-length (make-prim-obj (x86-prim-length 3) 1 #t #t))
    (table-set! table '##f64vector-length (make-prim-obj (x86-prim-length 3) 1 #t #t))

    (table-set! table '##vector-shrink!    (make-prim-obj (x86-prim-**vector-shrink! #f) 2 #t #f))

    (table-set! table '##u8vector-shrink!  (make-prim-obj (x86-prim-**vector-shrink! 0)  2 #t #f))
    (table-set! table '##s8vector-shrink!  (make-prim-obj (x86-prim-**vector-shrink! 0)  2 #t #f))
    (table-set! table '##u16vector-shrink! (make-prim-obj (x86-prim-**vector-shrink! 1)  2 #t #f))
    (table-set! table '##s16vector-shrink! (make-prim-obj (x86-prim-**vector-shrink! 1)  2 #t #f))
    (table-set! table '##u32vector-shrink! (make-prim-obj (x86-prim-**vector-shrink! 2)  2 #t #f))
    (table-set! table '##s32vector-shrink! (make-prim-obj (x86-prim-**vector-shrink! 2)  2 #t #f))
    (table-set! table '##f32vector-shrink! (make-prim-obj (x86-prim-**vector-shrink! 2)  2 #t #f))
    (table-set! table '##u64vector-shrink! (make-prim-obj (x86-prim-**vector-shrink! 3)  2 #t #f))
    (table-set! table '##s64vector-shrink! (make-prim-obj (x86-prim-**vector-shrink! 3)  2 #t #f))
    (table-set! table '##f64vector-shrink! (make-prim-obj (x86-prim-**vector-shrink! 3)  2 #t #f))

    (table-set! table '##make-uninterned-keyword (make-prim-obj (x86-prim-**make-uninterned keyword-desc) 2 #t #f))
    (table-set! table '##make-uninterned-symbol  (make-prim-obj (x86-prim-**make-uninterned symbol-desc)  2 #t #f))

    (table-set! table '##symbol-name        (make-prim-obj (x86-prim-field-ref 0) 1 #t #t))
    (table-set! table '##will-testator      (make-prim-obj (x86-prim-field-ref 1) 1 #t #t))
    (table-set! table '##will-action        (make-prim-obj (x86-prim-field-ref 2) 1 #t #t))
    (table-set! table '##ratnum-numerator   (make-prim-obj (x86-prim-field-ref 0) 1 #t #t))
    (table-set! table '##ratnum-denominator (make-prim-obj (x86-prim-field-ref 1) 1 #t #t))
    (table-set! table '##cpxnum-real        (make-prim-obj (x86-prim-field-ref 0) 1 #t #t))
    (table-set! table '##cpxnum-imag        (make-prim-obj (x86-prim-field-ref 1) 1 #t #t))
    (table-set! table '##continuation-denv  (make-prim-obj (x86-prim-field-ref 1) 1 #t #t))
    (table-set! table '##symbol-hash        (make-prim-obj (x86-prim-field-ref 1) 1 #t #t))
    (table-set! table '##keyword-name       (make-prim-obj (x86-prim-field-ref 0) 1 #t #t))
    (table-set! table '##keyword-hash       (make-prim-obj (x86-prim-field-ref 1) 1 #t #t))
    (table-set! table '##promise-state      (make-prim-obj (x86-prim-field-ref 0) 1 #t #t))
    (table-set! table '##foreign-tags       (make-prim-obj (x86-prim-field-ref 0) 1 #t #t))
    (table-set! table '##closure-code       (make-prim-obj (x86-prim-field-ref 0) 1 #t #t))
    (table-set! table '##keyword-interned?  (make-prim-obj (x86-prim-field-ref 2) 1 #t #t #t))
    (table-set! table '##symbol-interned?   (make-prim-obj (x86-prim-field-ref 2) 1 #t #t #t))
    (table-set! table '##unbox              (make-prim-obj (x86-prim-field-ref 0) 1 #t #t))

    (table-set! table '##symbol-name-set!        (make-prim-obj (x86-prim-field-set 0) 2 #t #t))
    (table-set! table '##will-testator-set!      (make-prim-obj (x86-prim-field-set 1) 2 #t #t))
    (table-set! table '##will-action-set!        (make-prim-obj (x86-prim-field-set 2) 2 #t #t))
    (table-set! table '##continuation-denv-set!  (make-prim-obj (x86-prim-field-set 1) 2 #t #t))
    (table-set! table '##symbol-hash-set!        (make-prim-obj (x86-prim-field-set 1) 2 #t #t))
    (table-set! table '##keyword-name-set!       (make-prim-obj (x86-prim-field-set 0) 2 #t #t))
    (table-set! table '##keyword-hash-set!       (make-prim-obj (x86-prim-field-set 1) 2 #t #t))
    (table-set! table '##promise-state-set!      (make-prim-obj (x86-prim-field-set 0) 2 #t #t))
    (table-set! table '##continuation-frame-set! (make-prim-obj (x86-prim-field-set 0) 2 #t #t))
    (table-set! table '##set-box!                (make-prim-obj (x86-prim-field-set 0) 2 #t #t))

    table))

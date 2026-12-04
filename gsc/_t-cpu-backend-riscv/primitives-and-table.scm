(define riscv-prim-**fx<  (riscv-compare-prim (condition-greater #t #t)))
(define riscv-prim-**fx<= (riscv-compare-prim (condition-greater #f #t)))
(define riscv-prim-**fx>  (riscv-compare-prim (condition-lesser #t #t)))
(define riscv-prim-**fx>= (riscv-compare-prim (condition-lesser #f #t)))
(define riscv-prim-**fx=  (riscv-compare-prim condition-not-equal))

(define (riscv-prim-**fxparity? parity)
  (const-nargs-prim 1 1 '((reg))
    (lambda (cgc result-action args arg1 tmp1)
      (riscv-andi cgc tmp1 arg1 (riscv-imm-int (imm-encode 1)))
      (am-cond-return cgc result-action
        (lambda (cgc lbl) ((if (eq? parity 'even) riscv-beqz riscv-bnez) cgc tmp1 (make-riscv-opnd lbl)))
        (lambda (cgc lbl) ((if (eq? parity 'even) riscv-bnez riscv-beqz) cgc tmp1 (make-riscv-opnd lbl)))
        true-opnd:  (int-opnd (imm-encode #t))
        false-opnd: (int-opnd (imm-encode #f))))))

(define (riscv-prim-**fxsign? sign)
  (const-nargs-prim 1 0 '((reg))
    (lambda (cgc result-action args arg1)
      (am-cond-return cgc result-action
        (lambda (cgc lbl) ((if (eq? sign 'positive) riscv-bgtz riscv-bltz) cgc arg1 (make-riscv-opnd lbl)))
        (lambda (cgc lbl) ((if (eq? sign 'positive) riscv-blez riscv-bgez) cgc arg1 (make-riscv-opnd lbl)))
        true-opnd:  (int-opnd (imm-encode #t))
        false-opnd: (int-opnd (imm-encode #f))))))

(define riscv-prim-**cons
  (lambda (cgc result-action args)
    (with-result-opnd cgc result-action args
      allowed-opnds: '(reg)
      fun:
        (lambda (result-reg result-opnd-in-args)
          (let* ((width (get-word-width cgc))
                 (size (* width 3))
                 (tag (desc-type-tag pair-desc))
                 (subtype (subtype-tag (ref-subtype pair-desc)))
                 (offset (+ tag (* 2 width))))

            (am-allocate-memory cgc result-reg size offset
              (codegen-context-frame cgc))

            (am-mov cgc
              (mem-opnd result-reg (- offset))
              (int-opnd (+ subtype (arithmetic-shift (* width 2) (fx+ head-type-tag-bits subtype-tag-bits))))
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

;; Doesn't support width not equal to (get-word-width cgc)
;; as am-return-opnd uses the default width
(define (riscv-object-dyn-read-prim desc #!optional (width #f))
  (if (imm-desc? desc)
    (compiler-internal-error "Object isn't a reference"))

  (const-nargs-prim 2 0 '((reg) (reg int))
    (lambda (cgc result-action args obj-reg index-opnd)
      (let* ((width (if width width (get-word-width cgc)))
             (index-shift (- (integer-length width) 1 type-tag-bits))
             (0-offset (body-offset (desc-type desc) width)))

        (if (> 0 index-shift)
          (compiler-internal-error "riscv-object-dyn-read-prim - Invalid index-shift"))

        (if (int-opnd? index-opnd)
          (am-return-opnd cgc result-action
            (mem-opnd obj-reg
              (+ (arithmetic-shift (int-opnd-value index-opnd) index-shift) 0-offset)))
          (with-result-opnd cgc result-action args
            allowed-opnds: '(reg)
            fun:
            (lambda (result-reg result-opnd-in-args)
              (cond
                ((<= 1 index-shift) ;; Multiply
                 (riscv-slli cgc result-reg index-opnd index-shift)
                 (riscv-add cgc result-reg obj-reg result-reg))
                ((>= -1 index-shift) ;; Divides
                 (riscv-srli cgc result-reg index-opnd (- index-shift))
                 (riscv-add cgc result-reg obj-reg result-reg))
                (else
                  (riscv-add cgc result-reg obj-reg index-opnd)))
              (am-return-opnd cgc result-action (mem-opnd result-reg 0-offset)))))))))

;; Doesn't support width not equal to (get-word-width cgc)
;; as am-mov uses the default width
(define (riscv-object-dyn-set-prim desc #!optional (width #f))
  (if (imm-desc? desc)
    (compiler-internal-error "Object isn't a reference"))

  (const-nargs-prim 3 0 '((reg) (reg int))
    (lambda (cgc result-action args obj-reg index-opnd new-val-opnd)
      (let* ((width (if width width (get-word-width cgc)))
             (index-shift (- (integer-length width) 1 type-tag-bits))
             (0-offset (body-offset (desc-type desc) width)))

        (if (> 0 index-shift)
          (compiler-internal-error "riscv-object-dyn-set-prim - Invalid index-shift"))

        (if (int-opnd? index-opnd)
          (am-mov cgc
            (mem-opnd obj-reg
              (+ (arithmetic-shift (int-opnd-value index-opnd) index-shift) 0-offset))
            new-val-opnd)
          (with-result-opnd cgc result-action args
            allowed-opnds: '(reg)
            fun:
            (lambda (result-reg result-opnd-in-args)
              (cond
                ((<= 1 index-shift) ;; Multiply
                 (riscv-slli cgc result-reg index-opnd index-shift)
                 (riscv-add cgc result-reg obj-reg result-reg))
                ((>= -1 index-shift) ;; Divides
                 (riscv-srli cgc result-reg index-opnd (- index-shift))
                 (riscv-add cgc result-reg obj-reg result-reg))
                (else
                  (riscv-add cgc result-reg obj-reg index-opnd)))
              (am-mov cgc (mem-opnd result-reg 0-offset) new-val-opnd))))
        (am-return-const cgc result-action (void))))))

(define (riscv-prim-**vector-length #!optional (width #f))
  (const-nargs-prim 1 0 '((reg))
    (lambda (cgc result-action args obj-reg)
      (let* ((width (if width width (get-word-width cgc)))
             (log2-width (- (integer-length width) 1))
             (header-offset (header-offset 'subtyped width))
             (shift-count (- (+ head-type-tag-bits subtype-tag-bits log2-width) type-tag-bits)))
        ;; Load header
        (am-mov cgc obj-reg (mem-opnd obj-reg header-offset))
        ;; Shift header in order to ony keep length in bytes
        ;; Divides that value by the number of bytes per word
        ;; Multiply by the tag width
        (riscv-srli cgc obj-reg obj-reg shift-count)
        (am-return-opnd cgc result-action obj-reg)))))

(define riscv-primitive-table
  (let ((table (make-table test: equal?)))
    (table-set! table '##identity       (make-prim-obj **identity-primitive    1 #t #t))
    (table-set! table '##not            (make-prim-obj **not-primitive         1 #t #t #t))
    (table-set! table '##void           (make-prim-obj **void-primitive        0 #t #t))
    (table-set! table '##eof-object     (make-prim-obj **eof-object-primitive  0 #t #t))
    (table-set! table '##eof-object?    (make-prim-obj **eof-object?-primitive 1 #t #t #t))
    (table-set! table '##eq?            (make-prim-obj **eq?-primitive         2 #t #t #t))
    (table-set! table '##null?          (make-prim-obj **null?-primitive       1 #t #f #t))
    (table-set! table '##fxzero?        (make-prim-obj **fxzero?-primitive     1 #t #t #t))

    (table-set! table '##fixnum?        (make-prim-obj riscv-prim-**fixnum?        1 #t #t #t))
    (table-set! table '##pair?          (make-prim-obj riscv-prim-**pair?          1 #t #t #t))
    (table-set! table '##special?       (make-prim-obj riscv-prim-**special?       1 #t #t #t))
    (table-set! table '##mem-allocated? (make-prim-obj riscv-prim-**mem-allocated? 1 #t #t #t))
    (table-set! table '##char?          (make-prim-obj riscv-prim-**char?          1 #t #t #t))

    (table-set! table '##boolean?       (make-prim-obj (riscv-prim-**boolean-or? tru-desc)  1 #t #t #t))
    (table-set! table '##false-or-null? (make-prim-obj (riscv-prim-**boolean-or? nul-desc)  1 #t #t #t))
    (table-set! table '##false-or-void? (make-prim-obj (riscv-prim-**boolean-or? void-desc) 1 #t #t #t))

    (table-set! table '##subtyped?     (make-prim-obj riscv-prim-**subtyped? 1 #t #t #t))
    (table-set! table '##vector?       (make-prim-obj (riscv-prim-**subtype? vector-desc)       1 #t #t #t))
    (table-set! table '##ratnum?       (make-prim-obj (riscv-prim-**subtype? ratnum-desc)       1 #t #t #t))
    (table-set! table '##cpxnum?       (make-prim-obj (riscv-prim-**subtype? cpxnum-desc)       1 #t #t #t))
    (table-set! table '##structure?    (make-prim-obj (riscv-prim-**subtype? structure-desc)    1 #t #t #t))
    (table-set! table '##meroon?       (make-prim-obj (riscv-prim-**subtype? meroon-desc)       1 #t #t #t))
    (table-set! table '##jazz?         (make-prim-obj (riscv-prim-**subtype? jazz-desc)         1 #t #t #t))
    (table-set! table '##symbol?       (make-prim-obj (riscv-prim-**subtype? symbol-desc)       1 #t #t #t))
    (table-set! table '##keyword?      (make-prim-obj (riscv-prim-**subtype? keyword-desc)      1 #t #t #t))
    (table-set! table '##frame?        (make-prim-obj (riscv-prim-**subtype? frame-desc)        1 #t #t #t))
    (table-set! table '##continuation? (make-prim-obj (riscv-prim-**subtype? continuation-desc) 1 #t #t #t))
    (table-set! table '##promise?      (make-prim-obj (riscv-prim-**subtype? promise-desc)      1 #t #t #t))
    (table-set! table '##procedure?    (make-prim-obj (riscv-prim-**subtype? procedure-desc)    1 #t #t #t))
    (table-set! table '##return?       (make-prim-obj (riscv-prim-**subtype? return-desc)       1 #t #t #t))
    (table-set! table '##foreign?      (make-prim-obj (riscv-prim-**subtype? foreign-desc)      1 #t #t #t))
    (table-set! table '##string?       (make-prim-obj (riscv-prim-**subtype? string-desc)       1 #t #t #t))
    (table-set! table '##s8vector?     (make-prim-obj (riscv-prim-**subtype? s8vector-desc)     1 #t #t #t))
    (table-set! table '##u8vector?     (make-prim-obj (riscv-prim-**subtype? u8vector-desc)     1 #t #t #t))
    (table-set! table '##s16vector?    (make-prim-obj (riscv-prim-**subtype? s16vector-desc)    1 #t #t #t))
    (table-set! table '##u16vector?    (make-prim-obj (riscv-prim-**subtype? u16vector-desc)    1 #t #t #t))
    (table-set! table '##s32vector?    (make-prim-obj (riscv-prim-**subtype? s32vector-desc)    1 #t #t #t))
    (table-set! table '##u32vector?    (make-prim-obj (riscv-prim-**subtype? u32vector-desc)    1 #t #t #t))
    (table-set! table '##f32vector?    (make-prim-obj (riscv-prim-**subtype? f32vector-desc)    1 #t #t #t))
    (table-set! table '##s64vector?    (make-prim-obj (riscv-prim-**subtype? s64vector-desc)    1 #t #t #t))
    (table-set! table '##u64vector?    (make-prim-obj (riscv-prim-**subtype? u64vector-desc)    1 #t #t #t))
    (table-set! table '##f64vector?    (make-prim-obj (riscv-prim-**subtype? f64vector-desc)    1 #t #t #t))
    (table-set! table '##flonum?       (make-prim-obj (riscv-prim-**subtype? flonum-desc)       1 #t #t #t))
    (table-set! table '##bignum?       (make-prim-obj (riscv-prim-**subtype? bignum-desc)       1 #t #t #t))

    (table-set! table '##fx+            (make-prim-obj riscv-prim-**fx+  2 #t #f))
    (table-set! table '##fx+?           (make-prim-obj riscv-prim-**fx+? 2 #t #t #t))
    (table-set! table '##fx-            (make-prim-obj riscv-prim-**fx-  2 #t #f))
    (table-set! table '##fx-?           (make-prim-obj riscv-prim-**fx-? 2 #t #t #t))
    (table-set! table '##fx<            (make-prim-obj riscv-prim-**fx<  2 #t #t))
    (table-set! table '##fx<=           (make-prim-obj riscv-prim-**fx<= 2 #t #t))
    (table-set! table '##fx>            (make-prim-obj riscv-prim-**fx>  2 #t #t))
    (table-set! table '##fx>=           (make-prim-obj riscv-prim-**fx>= 2 #t #t))
    (table-set! table '##fx=            (make-prim-obj riscv-prim-**fx=  2 #t #t))

    (table-set! table '##fxeven?        (make-prim-obj (riscv-prim-**fxparity? 'even)   1 #t #t #t))
    (table-set! table '##fxodd?         (make-prim-obj (riscv-prim-**fxparity? 'odd)    1 #t #t #t))
    (table-set! table '##fxnegative?    (make-prim-obj (riscv-prim-**fxsign? 'negative) 1 #t #t #t))
    (table-set! table '##fxpositive?    (make-prim-obj (riscv-prim-**fxsign? 'positive) 1 #t #t #t))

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

    (table-set! table '##cons           (make-prim-obj riscv-prim-**cons 2 #t #f))

    (table-set! table '##vector-ref     (make-prim-obj (riscv-object-dyn-read-prim vector-desc) 2 #t #t))
    (table-set! table '##vector-set!    (make-prim-obj (riscv-object-dyn-set-prim vector-desc) 3 #t #f))
    (table-set! table '##vector-length  (make-prim-obj (riscv-prim-**vector-length #f) 1 #t #t))

    table))

;;==============================================================================

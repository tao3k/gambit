;;;============================================================================
;;; File: "_t-native/lower-alloc.scm"
;;; ARM64 lowering for Gambit inline heap allocators (vectors, structures,
;;; values, lists, strings, u8vectors, small-vector builders, closure setup).
;;;============================================================================

;; Dynamic char-size load/store helpers driven strictly by probed ___LCS (0/1/2).
(define (nlow-emit-load-char-reg! t abi dst base-reg idx-reg)
  (let ((lcs (nabi-lcs abi)))
    (cond
      ((= lcs 0) (a64-ldrb-reg t dst base-reg idx-reg))
      ((= lcs 1) (a64-ldrh-reg t dst base-reg idx-reg))
      ((= lcs 2) (a64-ldr-w-reg t dst base-reg idx-reg))
      (else (error "nlow-emit-load-char-reg!: unsupported LCS" lcs)))))

(define (nlow-emit-store-char-reg! t abi src base-reg idx-reg)
  (let ((lcs (nabi-lcs abi)))
    (cond
      ((= lcs 0) (a64-strb-reg t src base-reg idx-reg))
      ((= lcs 1) (a64-strh-reg t src base-reg idx-reg))
      ((= lcs 2) (a64-str-w-reg t src base-reg idx-reg))
      (else (error "nlow-emit-store-char-reg!: unsupported LCS" lcs)))))

(define (nlow-emit-store-char-off! t abi src base-reg off scratch)
  (let ((lcs (nabi-lcs abi)))
    (cond
      ((and (= lcs 0) (>= off 0) (< off 4096))
       (a64-strb-imm t src base-reg off))
      ((and (= lcs 1) (>= off 0) (< off 8192) (= (bitwise-and off 1) 0))
       (a64-strh-imm t src base-reg off))
      ((and (= lcs 2) (>= off 0) (< off 16384) (= (bitwise-and off 3) 0))
       (a64-str-w-imm t src base-reg off))
      (else
       (a64-mov-imm64 t scratch off)
       (nlow-emit-store-char-reg! t abi src base-reg scratch)))))

(define (nlow-emit-store-u8-off! t src base-reg off scratch)
  (if (and (>= off 0) (< off 4096))
      (a64-strb-imm t src base-reg off)
      (begin
        (a64-mov-imm64 t scratch off)
        (a64-strb-reg t src base-reg scratch))))

;; Round byte count up to word multiple matching ___WORDS(bytes) * ___WS.
(define (nlow-round-bytes-to-words abi bytes)
  (let ((ws (nabi-ws abi)))
    (* (arithmetic-shift (+ bytes (- ws 1)) (- (nabi-lws abi))) ws)))

;; Helper: allocate one pair (car-reg . cdr-reg) on A64-HP and advance HP.
(define (nlow-emit-alloc-pair! t abi car-reg cdr-reg tmp-hd)
  (let ((ws    (nabi-ws abi))
        (pbody (nabi-pair-body abi)))
    (a64-mov-imm64 t tmp-hd
                   (nabi-make-hd abi (nabi-pair-bytes abi)
                                 (nabi-s-pair abi) (nabi-movable0 abi)))
    (a64-str-imm t tmp-hd A64-HP 0)
    (a64-str-imm t cdr-reg A64-HP (* (+ pbody (nabi-pair-cdr abi)) ws))
    (a64-str-imm t car-reg A64-HP (* (+ pbody (nabi-pair-car abi)) ws))
    (a64-add-imm t A64-HP A64-HP (nabi-cns-stride abi))))

;; Helper for MAKEVECTORSMALL1/2, MAKESTRINGSMALL1/2, MAKEU8VECTORSMALL1/2:
;; Allocates dynamic small array on A64-HP, writes tagged pointer into A64-X19.
(define (nlow-emit-make-small-vec! c elem-kind fill-expr-or-#f size-expr)
  (let* ((t     (nctx-text c))
         (abi   (nctx-abi c))
         (ws    (nabi-ws abi))
         (hdr-b (nabi-subtyped-hdr-bytes abi))
         (tbf   (nabi-tb-fixnum abi))
         (eshift (case elem-kind
                   ((vector)   (nabi-lws abi))
                   ((string)   (nabi-lcs abi))
                   ((u8vector) 0)))
         (esize  (arithmetic-shift 1 eshift))
         (stag   (case elem-kind
                   ((vector)   (nabi-s-vector abi))
                   ((string)   (nabi-s-string abi))
                   ((u8vector) (nabi-s-u8vector abi))))
         (ptag   (if (eq? elem-kind 'vector)
                     (nabi-t-vector abi)
                     (nabi-t-subtyped abi)))
         (lp     (gensym 'msv_lp))
         (done   (gensym 'msv_done)))
    ;; Evaluate size (tagged fixnum) -> x0, optional fill -> x1
    (nlow-val! c size-expr A64-X0 A64-X1)
    (if fill-expr-or-#f
        (begin
          (nlow-val! c fill-expr-or-#f A64-X1 A64-X2)
          (case elem-kind
            ((string)   (a64-lsr-imm t A64-X1 A64-X1 (nabi-tb abi)))
            ((u8vector) (a64-asr-imm t A64-X1 A64-X1 tbf)))))
    ;; x0 = untagged element count, x2 = byte length = n << eshift
    (a64-asr-imm t A64-X0 A64-X0 tbf)
    (if (= eshift 0)
        (a64-mov t A64-X2 A64-X0)
        (a64-lsl-imm t A64-X2 A64-X0 eshift))
    ;; Write header: (bytes << LF) | (stag << HTB) | MOVABLE0
    (a64-lsl-imm t A64-X3 A64-X2 (nabi-lf abi))
    (let ((tagbits (+ (arithmetic-shift stag (nabi-htb abi)) (nabi-movable0 abi))))
      (if (not (= tagbits 0))
          (begin
            (a64-mov-imm64 t A64-X4 tagbits)
            (a64-orr-reg t A64-X3 A64-X3 A64-X4))))
    (a64-str-imm t A64-X3 A64-HP 0)
    ;; Result pointer in x19 = hp + ptag
    (a64-add-imm t A64-X19 A64-HP ptag)
    ;; Advance hp to body start = hp + hdr-b
    (a64-add-imm t A64-HP A64-HP hdr-b)
    ;; Rounded total body bytes in x4 = (bytes + ws - 1) & ~(ws - 1)
    (a64-add-imm t A64-X4 A64-X2 (- ws 1))
    (a64-mov-imm64 t A64-X5 (- ws))
    (a64-and-reg t A64-X4 A64-X4 A64-X5)
    ;; Optional fill loop (using x3 = byte cursor 0..bytes-esize)
    (if fill-expr-or-#f
        (begin
          (a64-movz t A64-X3 0 0)
          (nbuf-label! t lp)
          (a64-cmp-reg t A64-X3 A64-X2)
          (a64-b-cond t A64-CS done)
          (case elem-kind
            ((vector)   (a64-str-reg t A64-X1 A64-HP A64-X3))
            ((string)   (nlow-emit-store-char-reg! t abi A64-X1 A64-HP A64-X3))
            ((u8vector) (a64-strb-reg t A64-X1 A64-HP A64-X3)))
          (a64-add-imm t A64-X3 A64-X3 esize)
          (a64-b t lp)
          (nbuf-label! t done)))
    ;; Bump hp past word-aligned body
    (a64-add-reg t A64-HP A64-HP A64-X4)))

;; Lower inline allocator and closure-setup statements. Returns #t if handled.
(define (nlow-alloc-stmt! c h args)
  (let* ((t     (nctx-text c))
         (abi   (nctx-abi c))
         (ws    (nabi-ws abi))
         (sbody (nabi-subtyped-body abi))
         (hdr-b (nabi-subtyped-hdr-bytes abi)))
    (cond
      ;; --- Word-Element Subtyped Allocators (Vector, Structure, Values) ---
      ((or (string=? h "BEGIN_ALLOC_VECTOR")
           (string=? h "BEGIN_ALLOC_STRUCTURE")
           (string=? h "BEGIN_ALLOC_VALUES"))
       (let ((n    (nlow-int-val (car args)))
             (stag (cond ((string=? h "BEGIN_ALLOC_VECTOR")    (nabi-s-vector abi))
                         ((string=? h "BEGIN_ALLOC_STRUCTURE") (nabi-s-structure abi))
                         (else                                 (nabi-s-boxvalues abi)))))
         (a64-mov-imm64 t A64-X8 (nabi-make-hd abi (* n ws) stag (nabi-movable0 abi)))
         (a64-str-imm t A64-X8 A64-HP 0))
       #t)

      ((or (string=? h "ADD_VECTOR_ELEM")
           (string=? h "ADD_STRUCTURE_ELEM")
           (string=? h "ADD_VALUES_ELEM"))
       (let ((i (nlow-int-val (car args))))
         (nlow-val! c (cadr args) A64-X0 A64-X1)
         (a64-str-off t A64-X0 A64-HP (* (+ i sbody) ws) A64-X1))
       #t)

      ((or (string=? h "END_ALLOC_VECTOR")
           (string=? h "END_ALLOC_STRUCTURE")
           (string=? h "END_ALLOC_VALUES"))
       (let ((n (nlow-int-val (car args))))
         (a64-add-offset t A64-HP A64-HP (* (+ n sbody) ws) A64-X8))
       #t)

      ;; --- Inline List Allocator ---
      ((string=? h "BEGIN_ALLOC_LIST")
       ;; BEGIN_ALLOC_LIST(n, last) -> ALLOC_PAIR(last, NUL)
       (nlow-val! c (cadr args) A64-X0 A64-X1)
       (a64-mov-imm64 t A64-X1 (nabi-nul abi))
       (nlow-emit-alloc-pair! t abi A64-X0 A64-X1 A64-X2)
       #t)

      ((string=? h "ADD_LIST_ELEM")
       ;; ADD_LIST_ELEM(i, val) -> ALLOC_PAIR(val, GET_PAIR())
       (nlow-val! c (cadr args) A64-X0 A64-X1)
       (a64-add-offset t A64-X1 A64-HP (+ (- (nabi-cns-stride abi)) (nabi-t-pair abi)) A64-X2)
       (nlow-emit-alloc-pair! t abi A64-X0 A64-X1 A64-X2)
       #t)

      ((string=? h "END_ALLOC_LIST")
       #t)

      ;; --- Inline String Allocator ---
      ((string=? h "BEGIN_ALLOC_STRING")
       (let* ((n     (nlow-int-val (car args)))
              (bytes (arithmetic-shift n (nabi-lcs abi))))
         (a64-mov-imm64 t A64-X8 (nabi-make-hd abi bytes (nabi-s-string abi) (nabi-movable0 abi)))
         (a64-str-imm t A64-X8 A64-HP 0))
       #t)

      ((string=? h "ADD_STRING_ELEM")
       (let ((i (nlow-int-val (car args))))
         (nlow-val! c (cadr args) A64-X0 A64-X1)
         (a64-lsr-imm t A64-X0 A64-X0 (nabi-tb abi))
         (nlow-emit-store-char-off! t abi A64-X0 A64-HP
                                    (+ hdr-b (arithmetic-shift i (nabi-lcs abi)))
                                    A64-X1))
       #t)

      ((string=? h "END_ALLOC_STRING")
       (let* ((n     (nlow-int-val (car args)))
              (bytes (arithmetic-shift n (nabi-lcs abi)))
              (tot   (+ hdr-b (nlow-round-bytes-to-words abi bytes))))
         (a64-add-offset t A64-HP A64-HP tot A64-X8))
       #t)

      ;; --- Inline U8vector Allocator ---
      ((string=? h "BEGIN_ALLOC_U8VECTOR")
       (let ((n (nlow-int-val (car args))))
         (a64-mov-imm64 t A64-X8 (nabi-make-hd abi n (nabi-s-u8vector abi) (nabi-movable0 abi)))
         (a64-str-imm t A64-X8 A64-HP 0))
       #t)

      ((string=? h "ADD_U8VECTOR_ELEM")
       (let ((i (nlow-int-val (car args))))
         (nlow-val! c (cadr args) A64-X0 A64-X1)
         (a64-asr-imm t A64-X0 A64-X0 (nabi-tb-fixnum abi))
         (nlow-emit-store-u8-off! t A64-X0 A64-HP (+ hdr-b i) A64-X1))
       #t)

      ((string=? h "END_ALLOC_U8VECTOR")
       (let* ((n   (nlow-int-val (car args)))
              (tot (+ hdr-b (nlow-round-bytes-to-words abi n))))
         (a64-add-offset t A64-HP A64-HP tot A64-X8))
       #t)

      ;; --- Dynamic Small-Array Builders (result in A64-X19 / GET_SMALL_ALLOC) ---
      ((string=? h "MAKEVECTORSMALL1")
       (nlow-emit-make-small-vec! c 'vector '("FIX" 0) (car args))
       #t)

      ((string=? h "MAKEVECTORSMALL2")
       (nlow-emit-make-small-vec! c 'vector (cadr args) (car args))
       #t)

      ((string=? h "MAKESTRINGSMALL1")
       (nlow-emit-make-small-vec! c 'string #f (car args))
       #t)

      ((string=? h "MAKESTRINGSMALL2")
       (nlow-emit-make-small-vec! c 'string (cadr args) (car args))
       #t)

      ((string=? h "MAKEU8VECTORSMALL1")
       (nlow-emit-make-small-vec! c 'u8vector #f (car args))
       #t)

      ((string=? h "MAKEU8VECTORSMALL2")
       (nlow-emit-make-small-vec! c 'u8vector (cadr args) (car args))
       #t)

      ;; --- Inline Closure Initialization (holds clo ptr in A64-X19) ---
      ((string=? h "BEGIN_SETUP_CLO")
       ;; BEGIN_SETUP_CLO(n, clo, lbl): ptr = BODY0_AS(clo); ptr[0] = LBL(lbl)
       (let ((lbl-n (nlow-int-val (caddr args))))
         (nlow-val! c (cadr args) A64-X19 A64-X0)
         (nlow-load-mlbl! c A64-X8 (+ (nctx-lbl0 c) lbl-n) A64-X9)
         (a64-str-off t A64-X8 A64-X19 (nabi-sub-off-word abi 0) A64-X9))
       #t)

      ((string=? h "ADD_CLO_ELEM")
       ;; ADD_CLO_ELEM(i, val): ptr[i + CLO_FREEVARS] = val (0-based i)
       (let* ((i   (nlow-int-val (car args)))
              (off (nabi-sub-off-word abi (+ i (nabi-clo-freevars abi)))))
         (nlow-val! c (cadr args) A64-X0 A64-X1)
         (a64-str-off t A64-X0 A64-X19 off A64-X1))
       #t)

      ((string=? h "END_SETUP_CLO")
       #t)

      (else #f))))

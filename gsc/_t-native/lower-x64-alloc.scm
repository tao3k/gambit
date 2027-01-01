;;;============================================================================
;;; File: "_t-native/lower-x64-alloc.scm"
;;; x86-64 lowering for Gambit inline heap allocators (vectors, structures,
;;; values, lists, strings, u8vectors, small-vector builders, closure setup).
;;;============================================================================

;; Dynamic char-size load/store helpers driven strictly by probed ___LCS (0/1/2).
(define (x64-emit-load-char-sib! t abi dst base idx scale-lg disp)
  (let ((lcs (nabi-lcs abi)))
    (cond
      ((= lcs 0) (x64-load8z-sib  t dst base idx scale-lg disp))
      ((= lcs 1) (x64-load16z-sib t dst base idx scale-lg disp))
      ((= lcs 2) (x64-load32z-sib t dst base idx scale-lg disp))
      (else (error "x64-emit-load-char-sib!: unsupported LCS" lcs)))))

(define (x64-emit-store-char-sib! t abi base idx scale-lg disp src)
  (let ((lcs (nabi-lcs abi)))
    (cond
      ((= lcs 0) (x64-store8-sib  t base idx scale-lg disp src))
      ((= lcs 1) (x64-store16-sib t base idx scale-lg disp src))
      ((= lcs 2) (x64-store32-sib t base idx scale-lg disp src))
      (else (error "x64-emit-store-char-sib!: unsupported LCS" lcs)))))

(define (x64-emit-store-char-off! t abi base off src)
  (let ((lcs (nabi-lcs abi)))
    (cond
      ((= lcs 0) (x64-store8-mem  t base off src))
      ((= lcs 1) (x64-store16-mem t base off src))
      ((= lcs 2) (x64-store32     t base off src))
      (else (error "x64-emit-store-char-off!: unsupported LCS" lcs)))))

;; Helper: allocate one pair (car-reg . cdr-reg) on X64-HP and advance HP.
(define (x64-emit-alloc-pair! t abi car-reg cdr-reg)
  (let ((ws    (nabi-ws abi))
        (pbody (nabi-pair-body abi)))
    (x64-mov-imm64 t X64-SCR
                   (nabi-make-hd abi (nabi-pair-bytes abi)
                                 (nabi-s-pair abi) (nabi-movable0 abi)))
    (x64-store64 t X64-HP 0 X64-SCR)
    (x64-store64 t X64-HP (* (+ pbody (nabi-pair-cdr abi)) ws) cdr-reg)
    (x64-store64 t X64-HP (* (+ pbody (nabi-pair-car abi)) ws) car-reg)
    (x64-add-imm t X64-HP (nabi-cns-stride abi))))

;; Helper for MAKEVECTORSMALL1/2, MAKESTRINGSMALL1/2, MAKEU8VECTORSMALL1/2:
;; Allocates dynamic small array on X64-HP, stores tagged pointer in ___temp.
(define (x64-emit-make-small-vec! c elem-kind fill-expr-or-#f size-expr)
  (let* ((t      (nctx-text c))
         (abi    (nctx-abi c))
         (ws     (nabi-ws abi))
         (hdr-b  (nabi-subtyped-hdr-bytes abi))
         (tbf    (nabi-tb-fixnum abi))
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
         (lp     (gensym 'xmsv_lp))
         (done   (gensym 'xmsv_done)))
    ;; rax = size (tagged fixnum), r9 = optional fill
    (x64-val! c size-expr X64-RAX 0)
    (if fill-expr-or-#f
        (begin
          (x64-val! c fill-expr-or-#f X64-R9 1)
          (case elem-kind
            ((string)   (x64-shr-imm t X64-R9 (nabi-tb abi)))
            ((u8vector) (x64-sar-imm t X64-R9 tbf)))))
    ;; r10 = byte length = (size >> tbf) << eshift
    (x64-sar-imm t X64-RAX tbf)
    (x64-mov t X64-R10 X64-RAX)
    (if (> eshift 0) (x64-shl-imm t X64-R10 eshift))
    ;; r11 = header = (bytes << LF) | (stag << HTB) | MOVABLE0
    (x64-mov t X64-R11 X64-R10)
    (x64-shl-imm t X64-R11 (nabi-lf abi))
    (let ((tagbits (+ (arithmetic-shift stag (nabi-htb abi)) (nabi-movable0 abi))))
      (if (not (= tagbits 0))
          (x64-or-imm t X64-R11 tagbits)))
    (x64-store64 t X64-HP 0 X64-R11)
    ;; Result pointer in ___temp = hp + ptag
    (x64-add-offset t X64-SCR X64-HP ptag)
    (x64-store-temp! c X64-SCR)
    ;; Advance hp to body start
    (x64-add-imm t X64-HP hdr-b)
    ;; Rounded body bytes in rax = (bytes + ws - 1) & ~(ws - 1)
    (x64-lea-mem t X64-RAX X64-R10 (- ws 1))
    (x64-and-imm t X64-RAX (- ws))
    ;; Optional fill loop (r11 = byte cursor 0..bytes-esize)
    (if fill-expr-or-#f
        (begin
          (x64-mov-imm64 t X64-R11 0)
          (nbuf-label! t lp)
          (x64-cmp-rr t X64-R11 X64-R10)
          (x64-jcc t X64-AE done)
          (case elem-kind
            ((vector)   (x64-store64-sib t X64-HP X64-R11 0 0 X64-R9))
            ((string)   (x64-emit-store-char-sib! t abi X64-HP X64-R11 0 0 X64-R9))
            ((u8vector) (x64-store8-sib t X64-HP X64-R11 0 0 X64-R9)))
          (x64-add-imm t X64-R11 esize)
          (x64-jmp t lp)
          (nbuf-label! t done)))
    ;; Bump hp past word-aligned body
    (x64-add-rr t X64-HP X64-RAX)))

;; Lower inline allocator and closure-setup statements. Returns #t if handled.
(define (x64-alloc-stmt! c h args)
  (let* ((t     (nctx-text c))
         (abi   (nctx-abi c))
         (ws    (nabi-ws abi))
         (sbody (nabi-subtyped-body abi))
         (hdr-b (nabi-subtyped-hdr-bytes abi)))
    (cond
      ((or (string=? h "BEGIN_ALLOC_VECTOR")
           (string=? h "BEGIN_ALLOC_STRUCTURE")
           (string=? h "BEGIN_ALLOC_VALUES"))
       (let ((n    (nlow-int-val (car args)))
             (stag (cond ((string=? h "BEGIN_ALLOC_VECTOR")    (nabi-s-vector abi))
                         ((string=? h "BEGIN_ALLOC_STRUCTURE") (nabi-s-structure abi))
                         (else                                 (nabi-s-boxvalues abi)))))
         (x64-mov-imm64 t X64-SCR (nabi-make-hd abi (* n ws) stag (nabi-movable0 abi)))
         (x64-store64 t X64-HP 0 X64-SCR))
       #t)

      ((or (string=? h "ADD_VECTOR_ELEM")
           (string=? h "ADD_STRUCTURE_ELEM")
           (string=? h "ADD_VALUES_ELEM"))
       (let ((i (nlow-int-val (car args))))
         (x64-val! c (cadr args) X64-RAX 0)
         (x64-store64 t X64-HP (* (+ i sbody) ws) X64-RAX))
       #t)

      ((or (string=? h "END_ALLOC_VECTOR")
           (string=? h "END_ALLOC_STRUCTURE")
           (string=? h "END_ALLOC_VALUES"))
       (let ((n (nlow-int-val (car args))))
         (x64-add-offset t X64-HP X64-HP (* (+ n sbody) ws)))
       #t)

      ((string=? h "BEGIN_ALLOC_LIST")
       (x64-val! c (cadr args) X64-RAX 0)
       (x64-mov-imm64 t X64-R9 (nabi-nul abi))
       (x64-emit-alloc-pair! t abi X64-RAX X64-R9)
       #t)

      ((string=? h "ADD_LIST_ELEM")
       (x64-val! c (cadr args) X64-RAX 0)
       (x64-add-offset t X64-R9 X64-HP (+ (- (nabi-cns-stride abi)) (nabi-t-pair abi)))
       (x64-emit-alloc-pair! t abi X64-RAX X64-R9)
       #t)

      ((string=? h "END_ALLOC_LIST") #t)

      ((string=? h "BEGIN_ALLOC_STRING")
       (let* ((n     (nlow-int-val (car args)))
              (bytes (arithmetic-shift n (nabi-lcs abi))))
         (x64-mov-imm64 t X64-SCR (nabi-make-hd abi bytes (nabi-s-string abi) (nabi-movable0 abi)))
         (x64-store64 t X64-HP 0 X64-SCR))
       #t)

      ((string=? h "ADD_STRING_ELEM")
       (let ((i (nlow-int-val (car args))))
         (x64-val! c (cadr args) X64-RAX 0)
         (x64-shr-imm t X64-RAX (nabi-tb abi))
         (x64-emit-store-char-off! t abi X64-HP
                                   (+ hdr-b (arithmetic-shift i (nabi-lcs abi)))
                                   X64-RAX))
       #t)

      ((string=? h "END_ALLOC_STRING")
       (let* ((n     (nlow-int-val (car args)))
              (bytes (arithmetic-shift n (nabi-lcs abi)))
              (tot   (+ hdr-b (nlow-round-bytes-to-words abi bytes))))
         (x64-add-offset t X64-HP X64-HP tot))
       #t)

      ((string=? h "BEGIN_ALLOC_U8VECTOR")
       (let ((n (nlow-int-val (car args))))
         (x64-mov-imm64 t X64-SCR (nabi-make-hd abi n (nabi-s-u8vector abi) (nabi-movable0 abi)))
         (x64-store64 t X64-HP 0 X64-SCR))
       #t)

      ((string=? h "ADD_U8VECTOR_ELEM")
       (let ((i (nlow-int-val (car args))))
         (x64-val! c (cadr args) X64-RAX 0)
         (x64-sar-imm t X64-RAX (nabi-tb-fixnum abi))
         (x64-store8-mem t X64-HP (+ hdr-b i) X64-RAX))
       #t)

      ((string=? h "END_ALLOC_U8VECTOR")
       (let* ((n   (nlow-int-val (car args)))
              (tot (+ hdr-b (nlow-round-bytes-to-words abi n))))
         (x64-add-offset t X64-HP X64-HP tot))
       #t)

      ((string=? h "MAKEVECTORSMALL1")
       (x64-emit-make-small-vec! c 'vector '("FIX" 0) (car args))
       #t)

      ((string=? h "MAKEVECTORSMALL2")
       (x64-emit-make-small-vec! c 'vector (cadr args) (car args))
       #t)

      ((string=? h "MAKESTRINGSMALL1")
       (x64-emit-make-small-vec! c 'string #f (car args))
       #t)

      ((string=? h "MAKESTRINGSMALL2")
       (x64-emit-make-small-vec! c 'string (cadr args) (car args))
       #t)

      ((string=? h "MAKEU8VECTORSMALL1")
       (x64-emit-make-small-vec! c 'u8vector #f (car args))
       #t)

      ((string=? h "MAKEU8VECTORSMALL2")
       (x64-emit-make-small-vec! c 'u8vector (cadr args) (car args))
       #t)

      ((string=? h "BEGIN_SETUP_CLO")
       (let ((lbl-n (nlow-int-val (caddr args))))
         (x64-val! c (cadr args) X64-RAX 0)
         (x64-store-temp! c X64-RAX)
         (x64-load-mlbl! c X64-R9 (+ (nctx-lbl0 c) lbl-n))
         (x64-store64 t X64-RAX (nabi-sub-off-word abi 0) X64-R9))
       #t)

      ((string=? h "ADD_CLO_ELEM")
       (let* ((i   (nlow-int-val (car args)))
              (off (nabi-sub-off-word abi (+ i (nabi-clo-freevars abi)))))
         (x64-val! c (cadr args) X64-RAX 0)
         (x64-load-temp! c X64-R9)
         (x64-store64 t X64-R9 off X64-RAX))
       #t)

      ((string=? h "END_SETUP_CLO") #t)

      (else #f))))

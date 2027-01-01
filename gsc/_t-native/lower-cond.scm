;;;============================================================================
;;; File: "_t-native/lower-cond.scm"
;;; ARM64 lowering for Gambit targ-proc-code conditional branches, type/bounds
;;; predicates, overflow-checked fixnum arithmetic, and f64 comparisons.
;;;
;;; Note on branch reach: every jump to an arbitrary target-lbl uses b19
;;; (±1 MiB) or b26 (±128 MiB), never b14 (tbz/tbnz ±32 KiB).
;;;============================================================================

;; Flatten nested FIXNUMSP2(FIXNUMSP1(a), b) / FLONUMSP2(...) chains.
(define (nlow-collect-pred-args x head1 head2)
  (let ((u (nlow-unwrap x)))
    (if (and (pair? u) (string? (car u)))
        (cond
          ((string=? (car u) head1) (list (cadr u)))
          ((string=? (car u) head2)
           (append (nlow-collect-pred-args (cadr u) head1 head2)
                   (list (caddr u))))
          (else (list u)))
        (list u))))

;; Helper for overflow-checked add/sub predicates: computes into tmp-lo first,
;; then branches on hardware V flag BEFORE storing into dest (zero aliasing or
;; condition-flag clobbering even when dest is STK or a global variable).
(define (nlow-branch-fix-ovf! c op args target-lbl sense? tmp-lo)
  (let* ((t   (nctx-text c))
         (abi (nctx-abi c))
         (imm (nlow-small-fix-imm abi (caddr args))))
    (if (and imm (>= imm 0))
        (let ((rx (nlow-eval-reg! c (cadr args) tmp-lo)))
          (if (eq? op 'add)
              (a64-adds-imm t tmp-lo rx imm)
              (a64-subs-imm t tmp-lo rx imm)))
        (let* ((rx (nlow-eval-reg! c (cadr args) tmp-lo))
               (ry (nlow-eval-reg! c (caddr args) (+ tmp-lo 1))))
          (if (eq? op 'add)
              (a64-adds-reg t tmp-lo rx ry)
              (a64-subs-reg t tmp-lo rx ry))))
    (if sense?
        (let ((skip (gensym 'ovf_skip)))
          (a64-b-cond t A64-VS skip)
          (nlow-store-loc! c (car args) tmp-lo (+ tmp-lo 1))
          (a64-b t target-lbl)
          (nbuf-label! t skip))
        (begin
          (a64-b-cond t A64-VS target-lbl)
          (nlow-store-loc! c (car args) tmp-lo (+ tmp-lo 1))))))

;; Emit conditional branch: jump to target-lbl if cond-expr evaluates to sense?.
(define (nlow-branch! c cond-expr target-lbl sense? tmp-lo)
  (let* ((t   (nctx-text c))
         (abi (nctx-abi c))
         (tb  (nabi-tb abi))
         (sb  (nabi-sb abi))
         (htb (nabi-htb abi))
         (u   (nlow-unwrap cond-expr))
         (inv (lambda (cc) (bitwise-xor cc 1))))
    (cond
      ((and (pair? u) (string? (car u)))
       (let ((h (car u))
             (args (cdr u)))
         (cond
           ((string=? h "NOT")
            (nlow-branch! c (car args) target-lbl (not sense?) tmp-lo))

           ((string=? h "NOTFALSEP")
            (nlow-val! c (car args) tmp-lo (+ tmp-lo 1))
            (a64-mov-imm64 t (+ tmp-lo 1) (nabi-fal abi))
            (a64-cmp-reg t tmp-lo (+ tmp-lo 1))
            (a64-b-cond t (if sense? A64-NE A64-EQ) target-lbl))

           ((string=? h "EQP")
            (nlow-val! c (car args) tmp-lo (+ tmp-lo 1))
            (nlow-val! c (cadr args) (+ tmp-lo 1) (+ tmp-lo 2))
            (a64-cmp-reg t tmp-lo (+ tmp-lo 1))
            (a64-b-cond t (if sense? A64-EQ A64-NE) target-lbl))

           ((string=? h "NULLP")
            (nlow-val! c (car args) tmp-lo (+ tmp-lo 1))
            (a64-mov-imm64 t (+ tmp-lo 1) (nabi-nul abi))
            (a64-cmp-reg t tmp-lo (+ tmp-lo 1))
            (a64-b-cond t (if sense? A64-EQ A64-NE) target-lbl))

           ((string=? h "POSSIBLYEQUALP")
            ;; (TYP(x) == TYP(y)) && MEM_ALLOCATED(x)
            (let ((skip (gensym 'peq_skip)))
              (nlow-val! c (car args) tmp-lo (+ tmp-lo 1))
              (nlow-val! c (cadr args) (+ tmp-lo 1) (+ tmp-lo 2))
              (if sense?
                  (begin
                    (a64-tbz t tmp-lo 0 skip) ;; local 3-insn skip
                    (a64-eor-reg t tmp-lo tmp-lo (+ tmp-lo 1))
                    (a64-tst-lowbits t tmp-lo tb)
                    (a64-b-cond t A64-EQ target-lbl)
                    (nbuf-label! t skip))
                  (begin
                    ;; Use tst+b.eq (b19 ±1 MiB), never tbz (b14 ±32 KiB)
                    (a64-tst-lowbits t tmp-lo 1)
                    (a64-b-cond t A64-EQ target-lbl)
                    (a64-eor-reg t tmp-lo tmp-lo (+ tmp-lo 1))
                    (a64-tst-lowbits t tmp-lo tb)
                    (a64-b-cond t A64-NE target-lbl)))))

           ;; --- Primary Tag Type Predicates ---
           ((string=? h "FIXNUMP")
            (let ((rx (nlow-eval-reg! c (car args) tmp-lo)))
              (a64-tst-lowbits t rx (nabi-tb-fixnum abi))
              (a64-b-cond t (if sense? A64-EQ A64-NE) target-lbl)))

           ((string=? h "FIXNUMSP")
            ;; All operands have (x & fmask) == 0 iff (OR of all x) & fmask == 0
            (let ((xs (nlow-collect-pred-args (car args) "FIXNUMSP1" "FIXNUMSP2"))
                  (tbf (nabi-tb-fixnum abi)))
              (let ((acc (nlow-eval-reg! c (car xs) tmp-lo)))
                (if (null? (cdr xs))
                    (a64-tst-lowbits t acc tbf)
                    (begin
                      (let loop ((rest (cdr xs)) (cur acc))
                        (if (pair? rest)
                            (let ((ry (nlow-eval-reg! c (car rest) (+ tmp-lo 1))))
                              (a64-orr-reg t tmp-lo cur ry)
                              (loop (cdr rest) tmp-lo))))
                      (a64-tst-lowbits t tmp-lo tbf))))
              (a64-b-cond t (if sense? A64-EQ A64-NE) target-lbl)))

           ((string=? h "FLONUMP")
            (let ((rx (nlow-eval-reg! c (car args) tmp-lo)))
              (a64-and-lowbits t tmp-lo rx tb)
              (a64-cmp-imm t tmp-lo (nabi-t-flonum abi))
              (a64-b-cond t (if sense? A64-EQ A64-NE) target-lbl)))

           ((or (string=? h "FLONUMSP") (string=? h "IFLONUMSP"))
            ;; When tFLONUM == (1<<TB)-1 (all tag bits set), AND of all operands == tFLONUM.
            (let* ((h1 (if (string=? h "FLONUMSP") "FLONUMSP1" "IFLONUMSP1"))
                   (h2 (if (string=? h "FLONUMSP") "FLONUMSP2" "IFLONUMSP2"))
                   (xs (nlow-collect-pred-args (car args) h1 h2))
                   (acc (nlow-eval-reg! c (car xs) tmp-lo)))
              (if (null? (cdr xs))
                  (a64-and-lowbits t tmp-lo acc tb)
                  (begin
                    (let loop ((rest (cdr xs)) (cur acc))
                      (if (pair? rest)
                          (let ((ry (nlow-eval-reg! c (car rest) (+ tmp-lo 1))))
                            (a64-and-reg t tmp-lo cur ry)
                            (loop (cdr rest) tmp-lo))))
                    (a64-and-lowbits t tmp-lo tmp-lo tb)))
              (a64-cmp-imm t tmp-lo (nabi-t-flonum abi))
              (a64-b-cond t (if sense? A64-EQ A64-NE) target-lbl)))

           ((string=? h "PAIRP")
            (let ((rx (nlow-eval-reg! c (car args) tmp-lo)))
              (a64-and-lowbits t tmp-lo rx tb)
              (a64-cmp-imm t tmp-lo (nabi-t-pair abi))
              (a64-b-cond t (if sense? A64-EQ A64-NE) target-lbl)))

           ((string=? h "VECTORP")
            (let ((rx (nlow-eval-reg! c (car args) tmp-lo)))
              (a64-and-lowbits t tmp-lo rx tb)
              (a64-cmp-imm t tmp-lo (nabi-t-vector abi))
              (a64-b-cond t (if sense? A64-EQ A64-NE) target-lbl)))

           ((string=? h "SUBTYPEDP")
            (let ((rx (nlow-eval-reg! c (car args) tmp-lo)))
              (a64-and-lowbits t tmp-lo rx tb)
              (a64-cmp-imm t tmp-lo (nabi-t-subtyped abi))
              (a64-b-cond t (if sense? A64-EQ A64-NE) target-lbl)))

           ((string=? h "CHARP")
            ;; Characters are non-negative ___tSPECIAL values: (x & mask) == tSPECIAL && x >= 0
            (let ((skip (gensym 'charp_skip)))
              (nlow-val! c (car args) tmp-lo (+ tmp-lo 1))
              (a64-and-lowbits t (+ tmp-lo 1) tmp-lo tb)
              (a64-cmp-imm t (+ tmp-lo 1) (nabi-t-char abi))
              (a64-b-cond t A64-NE (if sense? skip target-lbl))
              (a64-cmp-imm t tmp-lo 0)
              (a64-b-cond t (if sense? A64-GE A64-LT) target-lbl)
              (if sense? (nbuf-label! t skip))))

           ((string=? h "BOXP")
            ;; ___IS_ND_BOX: tSUBTYPED && (header >> HTB) == ((BOX_BYTES << SB) | sBOXVALUES)
            ;; Distinguishes 1-word boxes from multi-word values tuples sharing sBOXVALUES!
            (let ((skip     (gensym 'boxp_skip))
                  (expected (bitwise-ior (arithmetic-shift (nabi-box-bytes abi) sb)
                                         (nabi-s-boxvalues abi))))
              (nlow-val! c (car args) tmp-lo (+ tmp-lo 1))
              (a64-and-lowbits t (+ tmp-lo 1) tmp-lo tb)
              (a64-cmp-imm t (+ tmp-lo 1) (nabi-t-subtyped abi))
              (a64-b-cond t A64-NE (if sense? skip target-lbl))
              (a64-ldur t (+ tmp-lo 1) tmp-lo (nabi-sub-off-header abi))
              (a64-lsr-imm t (+ tmp-lo 1) (+ tmp-lo 1) htb)
              (if (< expected 4096)
                  (a64-cmp-imm t (+ tmp-lo 1) expected)
                  (begin
                    (a64-mov-imm64 t (+ tmp-lo 2) expected)
                    (a64-cmp-reg t (+ tmp-lo 1) (+ tmp-lo 2))))
              (a64-b-cond t (if sense? A64-EQ A64-NE) target-lbl)
              (if sense? (nbuf-label! t skip))))

           ((or (string=? h "PROCEDUREP") (string=? h "STRUCTUREP")
                (string=? h "STRINGP") (string=? h "SYMBOLP"))
            (let ((stag (cond ((string=? h "PROCEDUREP") (nabi-s-procedure abi))
                              ((string=? h "STRUCTUREP") (nabi-s-structure abi))
                              ((string=? h "STRINGP")    (nabi-s-string abi))
                              (else                      (nabi-s-symbol abi))))
                  (skip (gensym 'subp_skip)))
              (nlow-val! c (car args) tmp-lo (+ tmp-lo 1))
              (a64-and-lowbits t (+ tmp-lo 1) tmp-lo tb)
              (a64-cmp-imm t (+ tmp-lo 1) (nabi-t-subtyped abi))
              (a64-b-cond t A64-NE (if sense? skip target-lbl))
              (a64-ldur t (+ tmp-lo 1) tmp-lo (nabi-sub-off-header abi))
              (a64-lsr-imm t (+ tmp-lo 1) (+ tmp-lo 1) htb)
              (a64-and-lowbits t (+ tmp-lo 1) (+ tmp-lo 1) sb)
              (a64-cmp-imm t (+ tmp-lo 1) stag)
              (a64-b-cond t (if sense? A64-EQ A64-NE) target-lbl)
              (if sense? (nbuf-label! t skip))))

           ((string=? h "MUTABLEP")
            ;; Header tag != PERM: *(WORD*)(x & ~((1<<TB)-1)) & ((1<<HTB)-1) != PERM
            (nlow-val! c (car args) tmp-lo (+ tmp-lo 1))
            (a64-mov-imm64 t (+ tmp-lo 1) (nabi-tag-clear-mask abi))
            (a64-and-reg t tmp-lo tmp-lo (+ tmp-lo 1))
            (a64-ldr-imm t tmp-lo tmp-lo 0)
            (a64-and-lowbits t tmp-lo tmp-lo htb)
            (a64-cmp-imm t tmp-lo (nabi-perm abi))
            (a64-b-cond t (if sense? A64-NE A64-EQ) target-lbl))

           ((string=? h "VECTORINBOUNDSP")
            ;; (u64)(i >> TB_FIXNUM) < (u64)(header(v) >> (LF + LWS))
            (nlow-val! c (car args) tmp-lo (+ tmp-lo 1))
            (nlow-val! c (cadr args) (+ tmp-lo 1) (+ tmp-lo 2))
            (a64-asr-imm t (+ tmp-lo 1) (+ tmp-lo 1) (nabi-tb-fixnum abi))
            (a64-ldur t tmp-lo tmp-lo (nabi-vec-off-header abi))
            (a64-lsr-imm t tmp-lo tmp-lo (+ (nabi-lf abi) (nabi-lws abi)))
            (a64-cmp-reg t (+ tmp-lo 1) tmp-lo)
            (a64-b-cond t (if sense? A64-CC A64-CS) target-lbl))

           ;; --- Fixnum Comparisons ---
           ((or (string=? h "FIXLT") (string=? h "FIXLE")
                (string=? h "FIXGT") (string=? h "FIXGE") (string=? h "FIXEQ"))
            (let ((cc  (cond ((string=? h "FIXLT") A64-LT)
                             ((string=? h "FIXLE") A64-LE)
                             ((string=? h "FIXGT") A64-GT)
                             ((string=? h "FIXGE") A64-GE)
                             (else                 A64-EQ)))
                  (imm (nlow-small-fix-imm abi (cadr args))))
              (if imm
                  (let ((rx (nlow-eval-reg! c (car args) tmp-lo)))
                    (a64-cmp-imm t rx imm))
                  (let* ((rx (nlow-eval-reg! c (car args) tmp-lo))
                         (ry (nlow-eval-reg! c (cadr args) (+ tmp-lo 1))))
                    (a64-cmp-reg t rx ry)))
              (a64-b-cond t (if sense? cc (inv cc)) target-lbl)))

           ((string=? h "FIXZEROP")
            (let ((rx (nlow-eval-reg! c (car args) tmp-lo)))
              (if sense?
                  (a64-cbz t rx target-lbl)
                  (a64-cbnz t rx target-lbl))))

           ((or (string=? h "FIXEVENP") (string=? h "FIXODDP"))
            ;; Test bit TB_FIXNUM via lsr+tst+b.cond (b19 ±1 MiB, never b14!)
            (let ((rx (nlow-eval-reg! c (car args) tmp-lo))
                  (want-odd? (if (string=? h "FIXODDP") sense? (not sense?))))
              (a64-lsr-imm t tmp-lo rx (nabi-tb-fixnum abi))
              (a64-tst-lowbits t tmp-lo 1)
              (a64-b-cond t (if want-odd? A64-NE A64-EQ) target-lbl)))

           ;; --- Overflow-Checked Fixnum Add/Sub ---
           ((or (string=? h "FIXADDP_NOTFALSEP")
                (string=? h "FIXADDPCONSTY_NOTFALSEP")
                (string=? h "FIXADDPCONSTX_NOTFALSEP"))
            (nlow-branch-fix-ovf! c 'add args target-lbl sense? tmp-lo))

           ((or (string=? h "FIXSUBP_NOTFALSEP")
                (string=? h "FIXSUBPCONSTY_NOTFALSEP")
                (string=? h "FIXSUBPCONSTX_NOTFALSEP"))
            (nlow-branch-fix-ovf! c 'sub args target-lbl sense? tmp-lo))

           ;; --- Flonum Comparisons & F64FINITEP ---
           ((string=? h "F64FINITEP")
            (nlow-f64! c (car args) 0 1 tmp-lo)
            (a64-fmov-x-d t tmp-lo 0)
            (a64-mov-imm64 t (+ tmp-lo 1) #x7ff0000000000000)
            (a64-and-reg t tmp-lo tmp-lo (+ tmp-lo 1))
            (a64-cmp-reg t tmp-lo (+ tmp-lo 1))
            (a64-b-cond t (if sense? A64-NE A64-EQ) target-lbl))

           ((or (string=? h "F64LT") (string=? h "F64LE")
                (string=? h "F64GT") (string=? h "F64GE") (string=? h "F64EQ"))
            ;; IEEE-754 NaN semantics on ARM64 FCMP (N,Z,C,V = 0,0,1,1 on NaN):
            ;;   LT -> MI,  LE -> LS,  GT -> GT,  GE -> GE,  EQ -> EQ
            (let ((cc (cond ((string=? h "F64LT") A64-MI)
                            ((string=? h "F64LE") A64-LS)
                            ((string=? h "F64GT") A64-GT)
                            ((string=? h "F64GE") A64-GE)
                            (else                 A64-EQ))))
              (nlow-f64! c (car args) 0 1 tmp-lo)
              (nlow-f64! c (cadr args) 1 2 tmp-lo)
              (a64-fcmp-d t 0 1)
              (a64-b-cond t (if sense? cc (inv cc)) target-lbl)))

           (else
            (nlow-val! c u tmp-lo (+ tmp-lo 1))
            (a64-mov-imm64 t (+ tmp-lo 1) (nabi-fal abi))
            (a64-cmp-reg t tmp-lo (+ tmp-lo 1))
            (a64-b-cond t (if sense? A64-NE A64-EQ) target-lbl)))))
      (else
       (nlow-val! c u tmp-lo (+ tmp-lo 1))
       (a64-mov-imm64 t (+ tmp-lo 1) (nabi-fal abi))
       (a64-cmp-reg t tmp-lo (+ tmp-lo 1))
       (a64-b-cond t (if sense? A64-NE A64-EQ) target-lbl)))))

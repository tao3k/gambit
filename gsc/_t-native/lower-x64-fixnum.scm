;;;============================================================================
;;; File: "_t-native/lower-x64-fixnum.scm"
;;; x86-64 lowering for Gambit fixnum arithmetic, shifts, division/remainder,
;;; overflow-checked values, and fixnum/char conditional branches.
;;; Preserves X64-R3 (rdx) across idiv and X64-R4 (rcx) across variable shifts.
;;;============================================================================

;; Alias-free signed 64-bit division/remainder:
;;   mode = 'quo -> dst = (r1 / r2) << tbf
;;   mode = 'rem -> dst = r1 % r2
;;   mode = 'mod -> dst = Scheme modulo(r1, r2)
;; Preserves X64-R3 (rdx) and caller's live X64-RAX (when depth > 0).
(define (x64-emit-sdiv! c mode r1 r2 dst depth)
  (let* ((t         (nctx-text c))
         (abi       (nctx-abi c))
         (tbf       (nabi-tb-fixnum abi))
         (save-rax? (and (> depth 0) (not (= dst X64-RAX))))
         (s-rax     (x64-spill-off c depth))
         (s-div     (x64-spill-off c (+ depth 1)))
         (s-num     (x64-spill-off c (+ depth 2))))
    ;; Park divisor (and dividend for 'mod) in scratch stack slots first.
    (x64-store64 t X64-RSP s-div r2)
    (if (eq? mode 'mod)
        (x64-store64 t X64-RSP s-num r1))
    (if save-rax?
        (x64-store64 t X64-RSP s-rax X64-RAX))
    (x64-mov t X64-SCR X64-RDX) ;; save R3 (rdx)
    (x64-mov t X64-RAX r1)      ;; r1 may still be original R3
    (x64-cqo t)
    (x64-idiv-mem t X64-RSP s-div)
    (case mode
      ((quo)
       (x64-shl-imm t X64-RAX tbf)
       (x64-mov t dst X64-RAX))
      ((rem)
       (x64-mov t dst X64-RDX))
      ((mod)
       (let ((done (gensym 'xfmod_done)))
         ;; rdx = rem; adjust by +divisor if rem != 0 and sign(num) != sign(div)
         (x64-test-rr t X64-RDX X64-RDX)
         (x64-jcc t X64-E done)
         (x64-load64 t X64-RAX X64-RSP s-num)
         (x64-xor-rr t X64-RAX (begin (x64-load64 t X64-R11 X64-RSP s-div) X64-R11))
         (x64-test-rr t X64-RAX X64-RAX)
         (x64-jcc t X64-NS done)
         (x64-add-rr t X64-RDX X64-R11)
         (nbuf-label! t done)
         (x64-mov t dst X64-RDX))))
    (if (not (= dst X64-RDX))
        (x64-mov t X64-RDX X64-SCR))
    (if save-rax?
        (x64-load64 t X64-RAX X64-RSP s-rax))))

;; Alias-free variable shift preserving X64-R4 (rcx):
;;   loads shift count from [rsp + s-cnt] into rcx, shifts rx (or [rsp + s-x]
;;   when rx is #f) via shift-fn, optionally applies mask-or-#f, and writes dst.
(define (x64-emit-cl-shift! t shift-fn dst rx-or-#f s-x s-cnt mask-or-#f)
  (let ((w (if (= dst X64-RCX) X64-R11 dst)))
    (x64-mov t X64-SCR X64-RCX)
    (if rx-or-#f
        (x64-mov t w (if (= rx-or-#f X64-RCX) X64-SCR rx-or-#f))
        (x64-load64 t w X64-RSP s-x))
    (x64-load64 t X64-RCX X64-RSP s-cnt)
    (shift-fn t w)
    (if mask-or-#f (x64-and-imm t w mask-or-#f))
    (if (= dst X64-RCX)
        (x64-mov t X64-RCX w)
        (x64-mov t X64-RCX X64-SCR))))

;; Overflow-checked left shift: shifts [rsp + s-x] left by [rsp + s-y],
;; checks exact round-trip via sar, branches to fail-lbl on overflow, else -> dst.
(define (x64-emit-cl-shl-checked! t dst s-x s-y s-r fail-lbl)
  (let ((w (if (= dst X64-RCX) X64-R11 dst)))
    (x64-mov t X64-SCR X64-RCX)
    (x64-load64 t w X64-RSP s-x)
    (x64-load64 t X64-RCX X64-RSP s-y)
    (x64-shl-cl t w)
    (x64-store64 t X64-RSP s-r w)
    (x64-sar-cl t w)
    (x64-load64 t X64-RCX X64-RSP s-x)
    (x64-cmp-rr t w X64-RCX)
    (x64-mov t X64-RCX X64-SCR)
    (x64-jcc t X64-NE fail-lbl)
    (x64-load64 t dst X64-RSP s-r)))

;; Overflow-checked arithmetic branch predicates (FIXADDP_NOTFALSEP etc.):
;; Computes result into r-res, branches on OF=1 BEFORE storing to dest.
(define (x64-branch-fix-ovf! c op args target-lbl sense? depth)
  (let* ((t     (nctx-text c))
         (abi   (nctx-abi c))
         (tbf   (nabi-tb-fixnum abi))
         (r-res (x64-depth-reg depth)))
    (case op
      ((add sub)
       (let ((imm (x64-small-fix-imm abi (caddr args))))
         (if imm
             (let ((rx (x64-eval-reg! c (cadr args) depth)))
               (x64-mov t r-res rx)
               (if (eq? op 'add)
                   (x64-alu-ri t 0 r-res imm)
                   (x64-alu-ri t 5 r-res imm)))
             (x64-with-pair! c (cadr args) (caddr args) depth
               (lambda (rx ry)
                 (if (eq? op 'add)
                     (x64-emit-comm-binop! t x64-add-rr r-res rx ry)
                     (x64-emit-binop! t x64-sub-rr r-res rx ry)))))))
      ((neg)
       (let ((rx (x64-eval-reg! c (cadr args) depth)))
         (x64-mov t r-res rx)
         (x64-neg t r-res)))
      ((mul)
       (x64-with-pair! c (cadr args) (caddr args) depth
         (lambda (rx ry)
           ;; (rx >> tbf) * ry sets OF=1 iff exact signed 64-bit product overflows!
           (x64-mov t X64-SCR ry)
           (x64-mov t r-res rx)
           (x64-sar-imm t r-res tbf)
           (x64-imul-rr t r-res X64-SCR))))
      ((square)
       (let ((rx (x64-eval-reg! c (cadr args) depth)))
         (x64-mov t X64-SCR rx)
         (x64-mov t r-res rx)
         (x64-sar-imm t r-res tbf)
         (x64-imul-rr t r-res X64-SCR))))
    (if sense?
        (let ((skip (gensym 'xovf_skip)))
          (x64-jcc t X64-O skip)
          (x64-store-loc! c (car args) r-res depth)
          (x64-jmp t target-lbl)
          (nbuf-label! t skip))
        (begin
          (x64-jcc t X64-O target-lbl)
          (x64-store-loc! c (car args) r-res depth)))))

;; Lower fixnum value expressions. Returns #t if handled, #f otherwise.
(define (x64-fixnum-val! c h args dst depth)
  (let* ((t     (nctx-text c))
         (abi   (nctx-abi c))
         (tbf   (nabi-tb-fixnum abi))
         (fw    (nabi-fix-width abi))
         (fmask (- (arithmetic-shift 1 tbf))))
    (cond
      ((string=? h "GREATEST_FIXNUM")
       (x64-mov-imm64 t dst (nabi-fix abi (- (arithmetic-shift 1 (- fw 1)) 1)))
       #t)

      ((string=? h "LEAST_FIXNUM")
       (x64-mov-imm64 t dst (nabi-fix abi (- (arithmetic-shift 1 (- fw 1)))))
       #t)

      ((or (string=? h "FIXADD") (string=? h "FIXWRAPADD"))
       (let ((imm (x64-small-fix-imm abi (cadr args))))
         (if imm
             (let ((rx (x64-eval-reg! c (car args) depth)))
               (x64-add-offset t dst rx imm))
             (x64-with-pair! c (car args) (cadr args) depth
               (lambda (rx ry) (x64-emit-comm-binop! t x64-add-rr dst rx ry)))))
       #t)

      ((or (string=? h "FIXSUB") (string=? h "FIXWRAPSUB"))
       (let ((imm (x64-small-fix-imm abi (cadr args))))
         (if (and imm (x64-imm32? (- imm)))
             (let ((rx (x64-eval-reg! c (car args) depth)))
               (x64-add-offset t dst rx (- imm)))
             (x64-with-pair! c (car args) (cadr args) depth
               (lambda (rx ry) (x64-emit-binop! t x64-sub-rr dst rx ry)))))
       #t)

      ((or (string=? h "FIXMUL") (string=? h "FIXWRAPMUL"))
       (x64-with-pair! c (car args) (cadr args) depth
         (lambda (rx ry)
           (x64-mov t X64-SCR ry)
           (x64-sar-imm t X64-SCR tbf)
           (x64-mov t dst rx)
           (x64-imul-rr t dst X64-SCR)))
       #t)

      ((or (string=? h "FIXSQUARE") (string=? h "FIXWRAPSQUARE"))
       (let ((rx (x64-eval-reg! c (car args) depth)))
         (x64-mov t X64-SCR rx)
         (x64-sar-imm t X64-SCR tbf)
         (x64-mov t dst rx)
         (x64-imul-rr t dst X64-SCR))
       #t)

      ((or (string=? h "FIXNEG") (string=? h "FIXWRAPNEG"))
       (let ((rx (x64-eval-reg! c (car args) depth)))
         (x64-mov t dst rx)
         (x64-neg t dst))
       #t)

      ((or (string=? h "FIXXOR") (string=? h "FIXAND") (string=? h "FIXIOR"))
       (let ((op (cond ((string=? h "FIXXOR") x64-xor-rr)
                       ((string=? h "FIXAND") x64-and-rr)
                       (else                  x64-or-rr))))
         (x64-with-pair! c (car args) (cadr args) depth
           (lambda (rx ry) (x64-emit-comm-binop! t op dst rx ry))))
       #t)

      ((string=? h "FIXNOT")
       (let ((rx (x64-eval-reg! c (car args) depth)))
         (x64-mov t dst rx)
         (x64-xor-imm t dst fmask))
       #t)

      ((or (string=? h "FIXMAX") (string=? h "FIXMIN"))
       (let ((cc (if (string=? h "FIXMAX") X64-G X64-L)))
         (x64-with-pair! c (car args) (cadr args) depth
           (lambda (rx ry)
             (x64-cmp-rr t rx ry)
             (if (= dst rx)
                 (x64-cmov t (bitwise-xor cc 1) dst ry)
                 (begin
                   (x64-mov t dst ry)
                   (x64-cmov t cc dst rx))))))
       #t)

      ((or (string=? h "FIXQUO") (string=? h "FIXQUOCONSTY")
           (string=? h "FIXWRAPQUO") (string=? h "FIXWRAPQUOCONSTY")
           (string=? h "FIXREM") (string=? h "FIXREMCONSTY")
           (string=? h "FIXMOD") (string=? h "FIXMODCONSTY"))
       (let ((mode (cond ((or (string=? h "FIXREM") (string=? h "FIXREMCONSTY")) 'rem)
                         ((or (string=? h "FIXMOD") (string=? h "FIXMODCONSTY")) 'mod)
                         (else 'quo))))
         (x64-with-pair! c (car args) (cadr args) depth
           (lambda (rx ry) (x64-emit-sdiv! c mode rx ry dst depth))))
       #t)

      ;; --- Overflow-Checked Value Ops (return result or ___FAL) ---
      ((or (string=? h "FIXADDP") (string=? h "FIXADDPCONSTY") (string=? h "FIXADDPCONSTX"))
       (x64-with-pair! c (car args) (cadr args) depth
         (lambda (rx ry)
           (x64-emit-comm-binop! t x64-add-rr dst rx ry)
           (x64-mov-imm64 t X64-SCR (nabi-fal abi))
           (x64-cmov t X64-O dst X64-SCR)))
       #t)

      ((or (string=? h "FIXSUBP") (string=? h "FIXSUBPCONSTY"))
       (x64-with-pair! c (car args) (cadr args) depth
         (lambda (rx ry)
           (x64-emit-binop! t x64-sub-rr dst rx ry)
           (x64-mov-imm64 t X64-SCR (nabi-fal abi))
           (x64-cmov t X64-O dst X64-SCR)))
       #t)

      ((string=? h "FIXNEGP")
       (let ((rx (x64-eval-reg! c (car args) depth)))
         (x64-mov t dst rx)
         (x64-neg t dst)
         (x64-mov-imm64 t X64-SCR (nabi-fal abi))
         (x64-cmov t X64-O dst X64-SCR))
       #t)

      ((string=? h "FIXABSP")
       (let ((nonneg (gensym 'xfabs_ok))
             (rx     (x64-eval-reg! c (car args) depth)))
         (x64-mov t dst rx)
         (x64-test-rr t dst dst)
         (x64-jcc t X64-NS nonneg)
         (x64-neg t dst)
         (x64-mov-imm64 t X64-SCR (nabi-fal abi))
         (x64-cmov t X64-O dst X64-SCR)
         (nbuf-label! t nonneg))
       #t)

      ((or (string=? h "FIXMULP") (string=? h "FIXMULPCONSTY") (string=? h "FIXMULPCONSTX"))
       (x64-with-pair! c (car args) (cadr args) depth
         (lambda (rx ry)
           (x64-mov t X64-SCR ry)
           (x64-mov t dst rx)
           (x64-sar-imm t dst tbf)
           (x64-imul-rr t dst X64-SCR)
           (x64-mov-imm64 t X64-SCR (nabi-fal abi))
           (x64-cmov t X64-O dst X64-SCR)))
       #t)

      ;; --- Variable Shifts (exact Gambit bounds & sign-extension semantics) ---
      ((or (string=? h "FIXASHL") (string=? h "FIXWRAPASHL")
           (string=? h "FIXASHR") (string=? h "FIXWRAPASHR"))
       (let ((right? (or (string=? h "FIXASHR") (string=? h "FIXWRAPASHR"))))
         (x64-with-pair! c (car args) (cadr args) depth
           (lambda (rx ry)
             (let ((s-cnt (x64-spill-off c depth)))
               (x64-mov t X64-SCR ry)
               (x64-sar-imm t X64-SCR tbf)
               (x64-store64 t X64-RSP s-cnt X64-SCR)
               (x64-emit-cl-shift! t (if right? x64-sar-cl x64-shl-cl)
                                   dst rx 0 s-cnt (and right? fmask))))))
       #t)

      ((or (string=? h "FIXASHLP") (string=? h "FIXWRAPASHLP"))
       (let ((fail (gensym 'xashl_fail))
             (done (gensym 'xashl_done))
             (chk? (string=? h "FIXASHLP"))
             (s-x  (x64-spill-off c depth))
             (s-y  (x64-spill-off c (+ depth 1)))
             (s-r  (x64-spill-off c (+ depth 2))))
         (x64-with-pair! c (car args) (cadr args) depth
           (lambda (rx ry)
             (x64-store64 t X64-RSP s-x rx)
             (x64-mov t X64-SCR ry)
             (x64-sar-imm t X64-SCR tbf)
             (x64-cmp-imm t X64-SCR fw)
             (x64-jcc t X64-A fail) ;; unsigned > fw rejects < 0 and > fw
             (x64-store64 t X64-RSP s-y X64-SCR)
             (if chk?
                 (x64-emit-cl-shl-checked! t dst s-x s-y s-r fail)
                 (x64-emit-cl-shift! t x64-shl-cl dst #f s-x s-y #f))
             (x64-jmp t done)
             (nbuf-label! t fail)
             (x64-mov-imm64 t dst (nabi-fal abi))
             (nbuf-label! t done))))
       #t)

      ((string=? h "FIXASHRP")
       (let ((fail (gensym 'xashr_fail))
             (done (gensym 'xashr_done))
             (okc  (gensym 'xashr_okc))
             (s-x  (x64-spill-off c depth))
             (s-y  (x64-spill-off c (+ depth 1))))
         (x64-with-pair! c (car args) (cadr args) depth
           (lambda (rx ry)
             (x64-store64 t X64-RSP s-x rx)
             (x64-mov t X64-SCR ry)
             (x64-sar-imm t X64-SCR tbf)
             (x64-test-rr t X64-SCR X64-SCR)
             (x64-jcc t X64-S fail)
             (x64-cmp-imm t X64-SCR fw)
             (x64-jcc t X64-LE okc)
             (x64-mov-imm64 t X64-SCR fw)
             (nbuf-label! t okc)
             (x64-store64 t X64-RSP s-y X64-SCR)
             (x64-emit-cl-shift! t x64-sar-cl dst #f s-x s-y fmask)
             (x64-jmp t done)
             (nbuf-label! t fail)
             (x64-mov-imm64 t dst (nabi-fal abi))
             (nbuf-label! t done))))
       #t)

      ((or (string=? h "FIXASH") (string=? h "FIXASHP"))
       (let ((rshift (gensym 'xash_r))
             (fail   (gensym 'xash_fail))
             (done   (gensym 'xash_done))
             (chk?   (string=? h "FIXASHP"))
             (s-x    (x64-spill-off c depth))
             (s-y    (x64-spill-off c (+ depth 1)))
             (s-r    (x64-spill-off c (+ depth 2))))
         (x64-with-pair! c (car args) (cadr args) depth
           (lambda (rx ry)
             (x64-store64 t X64-RSP s-x rx)
             (x64-mov t X64-SCR ry)
             (x64-sar-imm t X64-SCR tbf)
             (x64-test-rr t X64-SCR X64-SCR)
             (x64-jcc t X64-S rshift)
             (x64-cmp-imm t X64-SCR fw)
             (if chk?
                 (x64-jcc t X64-G fail)
                 (let ((okl (gensym 'xash_okl)))
                   (x64-jcc t X64-LE okl)
                   (x64-mov-imm64 t X64-SCR fw)
                   (nbuf-label! t okl)))
             (x64-store64 t X64-RSP s-y X64-SCR)
             (if chk?
                 (x64-emit-cl-shl-checked! t dst s-x s-y s-r fail)
                 (x64-emit-cl-shift! t x64-shl-cl dst #f s-x s-y #f))
             (x64-jmp t done)
             (nbuf-label! t rshift)
             (x64-neg t X64-SCR)
             (x64-cmp-imm t X64-SCR fw)
             (if chk?
                 (x64-jcc t X64-G fail)
                 (let ((okr (gensym 'xash_okr)))
                   (x64-jcc t X64-LE okr)
                   (x64-mov-imm64 t X64-SCR fw)
                   (nbuf-label! t okr)))
             (x64-store64 t X64-RSP s-y X64-SCR)
             (x64-emit-cl-shift! t x64-sar-cl dst #f s-x s-y fmask)
             (x64-jmp t done)
             (if chk?
                 (begin
                   (nbuf-label! t fail)
                   (x64-mov-imm64 t dst (nabi-fal abi))))
             (nbuf-label! t done))))
       #t)

      ;; --- Char <-> Fixnum Conversions ---
      ((string=? h "FIXFROMCHR")
       (let ((diff (- (nabi-tb abi) tbf))
             (rx   (x64-eval-reg! c (car args) depth)))
         (x64-mov t dst rx)
         (x64-and-imm t dst (nabi-tag-clear-mask abi))
         (if (> diff 0) (x64-shr-imm t dst diff)))
       #t)

      ((string=? h "FIXTOCHR")
       (let ((diff (- (nabi-tb abi) tbf))
             (rx   (x64-eval-reg! c (car args) depth)))
         (x64-mov t dst rx)
         (if (> diff 0) (x64-shl-imm t dst diff))
         (x64-add-imm t dst (nabi-t-char abi)))
       #t)

      (else #f))))

;; Lower fixnum/char conditional branches. Returns #t if handled, #f otherwise.
(define (x64-fixnum-branch! c h args target-lbl sense? depth)
  (let* ((t   (nctx-text c))
         (abi (nctx-abi c))
         (inv (lambda (cc) (bitwise-xor cc 1))))
    (cond
      ((or (string=? h "FIXLT") (string=? h "FIXLE")
           (string=? h "FIXGT") (string=? h "FIXGE") (string=? h "FIXEQ")
           (string=? h "CHARLTP") (string=? h "CHARLEP")
           (string=? h "CHARGTP") (string=? h "CHARGEP") (string=? h "CHAREQP"))
       (let ((cc  (cond ((or (string=? h "FIXLT") (string=? h "CHARLTP")) X64-L)
                        ((or (string=? h "FIXLE") (string=? h "CHARLEP")) X64-LE)
                        ((or (string=? h "FIXGT") (string=? h "CHARGTP")) X64-G)
                        ((or (string=? h "FIXGE") (string=? h "CHARGEP")) X64-GE)
                        (else X64-E)))
             (imm (and (or (string=? h "FIXLT") (string=? h "FIXLE")
                           (string=? h "FIXGT") (string=? h "FIXGE") (string=? h "FIXEQ"))
                       (x64-small-fix-imm abi (cadr args)))))
         (if imm
             (let ((rx (x64-eval-reg! c (car args) depth)))
               (x64-cmp-imm t rx imm))
             (x64-with-pair! c (car args) (cadr args) depth
               (lambda (rx ry) (x64-cmp-rr t rx ry))))
         (x64-jcc t (if sense? cc (inv cc)) target-lbl))
       #t)

      ((string=? h "FIXZEROP")
       (let ((rx (x64-eval-reg! c (car args) depth)))
         (x64-test-rr t rx rx)
         (x64-jcc t (if sense? X64-E X64-NE) target-lbl))
       #t)

      ((string=? h "FIXPOSITIVEP")
       (let ((rx (x64-eval-reg! c (car args) depth)))
         (x64-cmp-imm t rx 0)
         (x64-jcc t (if sense? X64-G X64-LE) target-lbl))
       #t)

      ((string=? h "FIXNEGATIVEP")
       (let ((rx (x64-eval-reg! c (car args) depth)))
         (x64-test-rr t rx rx)
         (x64-jcc t (if sense? X64-S X64-NS) target-lbl))
       #t)

      ((or (string=? h "FIXEVENP") (string=? h "FIXODDP"))
       (let ((rx        (x64-eval-reg! c (car args) depth))
             (want-odd? (if (string=? h "FIXODDP") sense? (not sense?))))
         (x64-test-imm t rx (arithmetic-shift 1 (nabi-tb-fixnum abi)))
         (x64-jcc t (if want-odd? X64-NE X64-E) target-lbl))
       #t)

      ((or (string=? h "FIXADDP_NOTFALSEP") (string=? h "FIXADDPCONSTY_NOTFALSEP")
           (string=? h "FIXADDPCONSTX_NOTFALSEP") (string=? h "FIXSUBP_NOTFALSEP")
           (string=? h "FIXSUBPCONSTY_NOTFALSEP") (string=? h "FIXSUBPCONSTX_NOTFALSEP")
           (string=? h "FIXNEGP_NOTFALSEP") (string=? h "FIXMULP_NOTFALSEP")
           (string=? h "FIXMULPCONSTY_NOTFALSEP") (string=? h "FIXMULPCONSTX_NOTFALSEP")
           (string=? h "FIXSQUAREP_NOTFALSEP"))
       (let ((op (cond ((or (string=? h "FIXADDP_NOTFALSEP")
                            (string=? h "FIXADDPCONSTY_NOTFALSEP")
                            (string=? h "FIXADDPCONSTX_NOTFALSEP")) 'add)
                       ((or (string=? h "FIXSUBP_NOTFALSEP")
                            (string=? h "FIXSUBPCONSTY_NOTFALSEP")
                            (string=? h "FIXSUBPCONSTX_NOTFALSEP")) 'sub)
                       ((string=? h "FIXNEGP_NOTFALSEP") 'neg)
                       ((string=? h "FIXSQUAREP_NOTFALSEP") 'square)
                       (else 'mul))))
         (x64-branch-fix-ovf! c op args target-lbl sense? depth))
       #t)

      ((string=? h "FIXABSP_NOTFALSEP")
       (let ((nonneg (gensym 'xabsp_nn))
             (skip   (gensym 'xabsp_skip))
             (r-res  (x64-depth-reg depth)))
         (x64-val! c (cadr args) r-res depth)
         (x64-test-rr t r-res r-res)
         (x64-jcc t X64-NS nonneg)
         (x64-neg t r-res)
         (x64-jcc t X64-O (if sense? skip target-lbl))
         (nbuf-label! t nonneg)
         (x64-store-loc! c (car args) r-res depth)
         (if sense?
             (begin
               (x64-jmp t target-lbl)
               (nbuf-label! t skip))))
       #t)

      (else #f))))

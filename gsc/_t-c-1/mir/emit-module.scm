;;;============================================================================
;;; File: "mir/emit-module.scm"
;;; Direct-MIR statement lowering and module/function emission driver.
;;;============================================================================

(define (mir-emit-stmt! ctx x if-stack sw-reg-box nargs-end-box)
  (let* ((layout (mir-ctx-layout ctx))
         (lpfx (mir-ctx-lpfx ctx))
         (ws (mir-abi-ws layout))
         (lws (mir-abi-lws layout))
         (tb (mir-abi-tb layout))
         (tb-fx (mir-abi-tb-fixnum layout))
         (tmask (mir-abi-tmask layout))
         (fmask (mir-abi-fmask layout))
         (htb (mir-abi-htb layout))
         (lf (mir-abi-lf layout))
         (htmask (mir-abi-htmask layout))
         (smask (mir-abi-smask layout))
         (ref-body (mir-abi-ref-to-body layout))
         (pair-body (mir-abi-pair-body layout))
         (pair-size (mir-abi-pair-size layout))
         (pair-cdr (mir-abi-pair-cdr layout))
         (pair-car (mir-abi-pair-car layout))
         (sub-body (mir-abi-subtyped-body layout))
         (vec-body (mir-abi-vector-body layout))
         (flo-size (mir-abi-flonum-size layout))
         (box-size (mir-abi-box-size layout))
         (clo-fvars (mir-abi-clo-freevars layout))
         (lbl-entry (mir-abi-lbl-entry layout))
         (l-fixed (mir-ctx-l-fixed ctx))
         (self-reg (mir-ctx-self-reg ctx)))

  (cond ((not x) #f)
        ((eq? (car x) 'line) #f)
        ((eq? (car x) 'label)
         (let ((lbl (cdr x)))
           (cond ((targ-lbl-val? lbl)
                  (let ((n (targ-cell-val (targ-lbl-num lbl))))
                    (mir-emit-lbl-def! ctx
                     (string-append lpfx "sw" (number->string n)))
                    (mir-emit-lbl-def! ctx
                     (string-append lpfx "g" (number->string n)))))
                 ((targ-lbl-goto? lbl)
                  (let ((n (targ-cell-val (targ-lbl-num lbl))))
                    (mir-emit-lbl-def! ctx
                     (string-append lpfx "g" (number->string n))))))))
        ((eq? (car x) 'append)
         (mir-emit-lbl-def! ctx l-fixed))
        ((eq? (car x) 'seq)
         (for-each
          (lambda (sub)
            (mir-emit-stmt! ctx sub if-stack sw-reg-box nargs-end-box))
          (cdr x)))
        ((eq? (car x) 'set-r)
         (let ((dst (mir-gvm-reg-var ctx (cadr x))))
           (mir-mark-reg-dirty! ctx (cadr x))
           (mir-eval-expr ctx (caddr x) dst)
           (mir-reset-temps! ctx)))
        (else
         (let ((h (car x))
               (args (cdr x)))
           (cond ((or (string=? h "NOTHING")
                      (string=? h "END_SETUP_CLO"))
                  #f)
                 ((string=? h "END_ALLOC_LIST")
                  (mir-flush-list-alloc! ctx))
                 ((or (string=? h "END_SWITCH")
                      (string=? h "END_SWITCH_FIXNUM")
                      (string=? h "END_SWITCH_CHAR"))
                  (set-car! sw-reg-box #f))
                 ((string=? h "END_SWITCH_SYMKEY")
                  (let ((info (car sw-reg-box)))
                    (mir-emit-lbl-def! ctx (cadr info))
                    (set-car! sw-reg-box #f)))
                 ((string=? h "DEF_GLBL")
                  (mir-emit-lbl-def! ctx (targ-mir-glbl-label lpfx (car args))))
                 ((string=? h "GOTO")
                  (mir-emit-op! ctx "jmp" (targ-mir-glbl-label lpfx (car args))))
                 ((string=? h "IF")
                  (let ((l-endif (mir-fresh-lbl! ctx)))
                    (mir-emit-cond-branch! ctx (car args) #f l-endif)
                    (set-car! if-stack (cons l-endif (car if-stack)))))
                 ((string=? h "END_IF")
                  (let ((top (caar if-stack)))
                    (set-car! if-stack (cdar if-stack))
                    (mir-emit-lbl-def! ctx top)))
                 ((string=? h "IF_GOTO")
                  (mir-emit-cond-branch! ctx (car args)
                                     #t
                                     (targ-mir-glbl-label lpfx (cadr args))))
                 ((string=? h "IF_NARGS_EQ")
                  (let* ((entry (or (car nargs-end-box)
                                    (let ((l (mir-fresh-lbl! ctx))
                                          (tna (mir-reg-i64! ctx "v_na")))
                                      (mir-emit-op! ctx "mov"
                                                tna
                                                (mir-mem-i64 "___ps" (mir-abi-ps-na layout)))
                                      (let ((p (cons l tna)))
                                        (set-car! nargs-end-box p)
                                        p))))
                         (l-done (car entry))
                         (tna (cdr entry))
                         (l-next (mir-fresh-lbl! ctx)))
                    (mir-emit-op! ctx "bne"
                              l-next
                              tna
                              (number->string (car args)))
                    (mir-emit-stmt! ctx (cadr args)
                                if-stack
                                sw-reg-box
                                (list #f))
                    (mir-emit-op! ctx "jmp" l-done)
                    (mir-emit-lbl-def! ctx l-next)))
                 ((string=? h "WRONG_NARGS")
                  (let ((tl (mir-lbl-addr-into! ctx
                             (mir-fresh-t! ctx)
                             (targ-mir-unwrap-int (car args)))))
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "___ps" (mir-abi-ps-temp1 layout))
                              tl)
                    (mir-emit-jump-pc! ctx
                     (mir-mem-i64 "___ps" (mir-abi-ps-h-wrong-nargs layout)))
                    (if (car nargs-end-box)
                        (begin
                          (mir-emit-lbl-def! ctx (caar nargs-end-box))
                          (set-car! nargs-end-box #f)))))
                 ((string=? h "GET_REST")
                  (let* ((entry (car nargs-end-box))
                         (tna (if entry
                                  (cdr entry)
                                  (let ((t (mir-reg-i64! ctx "v_na")))
                                    (mir-emit-op! ctx "mov"
                                              t
                                              (mir-mem-i64 "___ps" (mir-abi-ps-na layout)))
                                    t)))
                         (tl (mir-fresh-t! ctx))
                         (l-skip (mir-fresh-lbl! ctx)))
                    (mir-emit-op! ctx "blt" l-skip tna "0")
                    (mir-lbl-addr-into! ctx tl (targ-mir-unwrap-int (car args)))
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "___ps" (mir-abi-ps-temp1 layout))
                              tl)
                    (mir-emit-jump-pc! ctx
                     (mir-mem-i64 "___ps" (mir-abi-ps-h-get-rest layout)))
                    (mir-emit-lbl-def! ctx l-skip)
                    (if entry
                        (begin
                          (mir-emit-lbl-def! ctx (car entry))
                          (set-car! nargs-end-box #f)))))
                 ((or (string=? h "GET_KEY")
                      (string=? h "GET_REST_KEY")
                      (string=? h "GET_KEY_REST"))
                  (let* ((entry (car nargs-end-box))
                         (tna (if entry
                                  (cdr entry)
                                  (let ((t (mir-reg-i64! ctx "v_na")))
                                    (mir-emit-op! ctx "mov"
                                              t
                                              (mir-mem-i64 "___ps" (mir-abi-ps-na layout)))
                                    t)))
                         (tl (mir-fresh-t! ctx))
                         (l-skip (mir-fresh-lbl! ctx))
                         (nb-req-opt (+ (cadr args) (caddr args))))
                    (mir-emit-op! ctx "blt" l-skip tna "0")
                    (let ((rk (mir-eval-expr-opnd ctx (list-ref args 4))))
                      (mir-lbl-addr-into! ctx tl (targ-mir-unwrap-int (car args)))
                      (mir-emit-op! ctx "mov"
                                (mir-mem-i64 "___ps" (mir-abi-ps-temp1 layout))
                                tl)
                      (mir-emit-op! ctx "mov"
                                (mir-mem-i64 "___ps" (mir-abi-ps-temp2 layout))
                                (number->string nb-req-opt))
                      (mir-emit-op! ctx "mov"
                                (mir-mem-i64 "___ps" (mir-abi-ps-temp3 layout))
                                rk)
                      (if (string=? h "GET_KEY")
                          (mir-emit-jump-pc! ctx
                           (mir-mem-i64 "___ps" (mir-abi-ps-h-get-key layout)))
                          (begin
                            (mir-emit-op! ctx "mov"
                                      (mir-mem-i64 "___ps" (mir-abi-ps-temp4 layout))
                                      (if (string=? h "GET_REST_KEY") "1" "0"))
                            (mir-emit-jump-pc! ctx
                             (mir-mem-i64 "___ps"
                                      (mir-abi-ps-h-get-key-rest layout))))))
                    (mir-emit-lbl-def! ctx l-skip)
                    (if entry
                        (begin
                          (mir-emit-lbl-def! ctx (car entry))
                          (set-car! nargs-end-box #f)))))
                 ((string=? h "SET_NARGS")
                  (mir-emit-op! ctx "mov"
                            (mir-mem-i64 "___ps" (mir-abi-ps-na layout))
                            (number->string (car args))))
                 ((string=? h "ADJFP")
                  (mir-touch-fp-rw! ctx)
                  (let ((delta-bytes (* (car args) ws)))
                    (cond ((> delta-bytes 0)
                           (mir-emit-op! ctx "sub"
                                     "v_fp"
                                     "v_fp"
                                     (number->string delta-bytes)))
                          ((< delta-bytes 0)
                           (mir-emit-op! ctx "add"
                                     "v_fp"
                                     "v_fp"
                                     (number->string (- delta-bytes)))))))
                 ((string=? h "PUSH")
                  (mir-touch-fp-rw! ctx)
                  (let ((rv (mir-eval-expr-opnd ctx (car args))))
                    (mir-emit-op! ctx "sub" "v_fp" "v_fp" (number->string ws))
                    (mir-emit-op! ctx "mov" (mir-mem-i64 "v_fp" 0) rv)))
                 ((string=? h "SET_W")
                  (let ((wv (mir-reg-i64! ctx (targ-mir-wvar-name (car args)))))
                    (mir-eval-expr ctx (cadr args) wv)))
                 ((string=? h "SET_STK")
                  (mir-reg-i64! ctx "v_fp")
                  (let ((rv (mir-eval-expr-opnd ctx (cadr args))))
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "v_fp" (* (- (car args)) ws))
                              rv)))
                 ((string=? h "SET_STK_W")
                  (mir-reg-i64! ctx "v_fp")
                  (let ((wv (mir-reg-i64! ctx (targ-mir-wvar-name (cadr args)))))
                    (mir-eval-expr ctx (caddr args) wv)
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "v_fp" (* (- (car args)) ws))
                              wv)))
                 ((string=? h "SET_F64")
                  (let ((fv (mir-reg-f64! ctx (targ-mir-f64var-name (car args)))))
                    (mir-eval-f64 ctx (cadr args) fv)))
                 ((string=? h "SET_GLO")
                  (let ((rv (mir-eval-expr-opnd ctx (caddr args)))
                        (ga (mir-glo-addr-reg ctx (cdadr args))))
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 ga (mir-abi-glo-val layout))
                              rv)))
                 ((string=? h "POLL")
                  (mir-reg-i64! ctx "v_fp")
                  (let ((tst (mir-fresh-t! ctx))
                        (tl (mir-fresh-t! ctx))
                        (l-ok (mir-fresh-lbl! ctx)))
                    (mir-emit-op! ctx "mov"
                              tst
                              (mir-mem-i64 "___ps"
                                       (mir-abi-ps-stack-trip layout)))
                    (mir-emit-op! ctx "ubge" l-ok "v_fp" tst)
                    (mir-lbl-addr-into! ctx tl (targ-mir-unwrap-int (car args)))
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "___ps" (mir-abi-ps-temp1 layout))
                              tl)
                    (mir-emit-jump-pc! ctx
                     (mir-mem-i64 "___ps"
                              (mir-abi-ps-h-stack-limit layout)))
                    (mir-emit-lbl-def! ctx l-ok)))
                 ((or (string=? h "CHECK_HEAP")
                      (string=? h "CHECK_HEAP_FLO"))
                  (mir-flush-list-alloc! ctx)
                  (mir-reg-i64! ctx "v_hp")
                  (let ((thl (mir-fresh-t! ctx))
                        (tl (mir-fresh-t! ctx))
                        (l-ok (mir-fresh-lbl! ctx)))
                    (mir-emit-op! ctx "mov"
                              thl
                              (mir-mem-i64 "___ps"
                                       (mir-abi-ps-heap-limit layout)))
                    (mir-emit-op! ctx "uble" l-ok "v_hp" thl)
                    (mir-lbl-addr-into! ctx tl (targ-mir-unwrap-int (car args)))
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "___ps" (mir-abi-ps-temp1 layout))
                              tl)
                    (mir-emit-jump-pc! ctx
                     (mir-mem-i64 "___ps"
                              (mir-abi-ps-h-heap-limit layout)))
                    (mir-emit-lbl-def! ctx l-ok)))
                 ((string=? h "BEGIN_SETUP_CLO")
                  (let ((rc (mir-eval-expr-reg ctx (cadr args)))
                        (cp (mir-reg-i64! ctx "v_cloptr"))
                        (tl (mir-fresh-t! ctx)))
                    (mir-emit-op! ctx "add"
                              cp
                              rc
                              (number->string
                               (- (* ref-body ws)
                                  (mir-abi-t-subtyped layout))))
                    (mir-lbl-addr-into! ctx tl (targ-mir-unwrap-int (caddr args)))
                    (mir-emit-op! ctx "mov" (mir-mem-i64 cp (* lbl-entry ws)) tl)))
                 ((string=? h "ADD_CLO_ELEM")
                  (let ((rv (mir-eval-expr-opnd ctx (cadr args)))
                        (cp (mir-reg-i64! ctx "v_cloptr")))
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 cp (* (+ (car args) clo-fvars) ws))
                              rv)))
                 ((string=? h "BEGIN_ALLOC_LIST")
                  (mir-touch-hp-rw! ctx)
                  (let ((rl (mir-eval-expr-opnd ctx (cadr args)))
                        (hd (mir-make-hd-words-str layout
                             pair-size
                             (mir-abi-s-pair layout)))
                        (stride (* (+ pair-body pair-size) ws)))
                    (mir-emit-op! ctx "mov" (mir-mem-i64 "v_hp" 0) hd)
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "v_hp" (* (+ pair-body pair-cdr) ws))
                              (number->string (mir-abi-imm-nul layout)))
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "v_hp" (* (+ pair-body pair-car) ws))
                              rl)
                    (mir-ctx-list-alloc-off-set! ctx stride)))
                 ((string=? h "ADD_LIST_ELEM")
                  (let* ((re (mir-eval-expr-opnd ctx (cadr args)))
                         (off (mir-ctx-list-alloc-off ctx))
                         (tp (mir-fresh-t! ctx))
                         (hd (mir-make-hd-words-str layout
                              pair-size
                              (mir-abi-s-pair layout)))
                         (stride (* (+ pair-body pair-size) ws))
                         (prev-off (+ (- off stride)
                                      (mir-abi-t-pair layout)
                                      (* (- pair-body ref-body) ws))))
                    (mir-reg-i64! ctx "v_hp")
                    (mir-ctx-dirty-hp?-set! ctx #t)
                    (mir-emit-op! ctx "add" tp "v_hp" (number->string prev-off))
                    (mir-emit-op! ctx "mov" (mir-mem-i64 "v_hp" off) hd)
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "v_hp" (+ off (* (+ pair-body pair-cdr) ws)))
                              tp)
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "v_hp" (+ off (* (+ pair-body pair-car) ws)))
                              re)
                    (mir-ctx-list-alloc-off-set! ctx (+ off stride))))
                 ((or (string=? h "BEGIN_ALLOC_VECTOR")
                      (string=? h "BEGIN_ALLOC_VALUES")
                      (string=? h "BEGIN_ALLOC_STRUCTURE"))
                  (mir-reg-i64! ctx "v_hp")
                  (let* ((n (targ-mir-unwrap-int (car args)))
                         (sub (cond ((string=? h "BEGIN_ALLOC_VECTOR")
                                     (mir-abi-s-vector layout))
                                    ((string=? h "BEGIN_ALLOC_STRUCTURE")
                                     (mir-abi-s-structure layout))
                                    (else
                                     (mir-abi-s-boxvalues layout))))
                         (hd (mir-make-hd-words-str layout n sub)))
                    (mir-emit-op! ctx "mov" (mir-mem-i64 "v_hp" 0) hd)))
                 ((or (string=? h "ADD_VECTOR_ELEM")
                      (string=? h "ADD_VALUES_ELEM")
                      (string=? h "ADD_STRUCTURE_ELEM"))
                  (mir-reg-i64! ctx "v_hp")
                  (let* ((re (mir-eval-expr-opnd ctx (cadr args)))
                         (bwords (if (string=? h "ADD_VECTOR_ELEM")
                                     vec-body
                                     sub-body)))
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "v_hp" (* (+ (car args) bwords) ws))
                              re)))
                 ((or (string=? h "END_ALLOC_VECTOR")
                      (string=? h "END_ALLOC_VALUES")
                      (string=? h "END_ALLOC_STRUCTURE"))
                  (mir-touch-hp-rw! ctx)
                  (let* ((n (targ-mir-unwrap-int (car args)))
                         (bwords (if (string=? h "END_ALLOC_VECTOR")
                                     vec-body
                                     sub-body)))
                    (mir-emit-op! ctx "add"
                              "v_hp"
                              "v_hp"
                              (number->string (* (+ n bwords) ws)))))
                 ((targ-mir-homovec-alloc-begin-spec h layout)
                  =>
                  (lambda (sp)
                    (mir-reg-i64! ctx "v_hp")
                    (let* ((n (targ-mir-unwrap-int (car args)))
                           (bytes (* n (expt 2 (mir-hv-shift sp))))
                           (hd (mir-make-hd-bytes-str layout
                                bytes
                                (mir-hv-sub sp)
                                (mir-abi-hd-movable0 layout))))
                      (mir-emit-op! ctx "mov" (mir-mem-i64 "v_hp" 0) hd))))
                 ((targ-mir-homovec-alloc-add-spec h layout)
                  =>
                  (lambda (sp)
                    (mir-reg-i64! ctx "v_hp")
                    (let* ((idx (car args))
                           (off (+ (* sub-body ws)
                                   (* idx (expt 2 (mir-hv-shift sp)))))
                           (vk (mir-hv-vkind sp)))
                      (cond ((eq? vk 'f32)
                             (let ((fv (mir-eval-f64 ctx (cadr args) #f))
                                   (sf (mir-fresh-f32t! ctx)))
                               (mir-emit-op! ctx "d2f" sf fv)
                               (mir-emit-op! ctx "fmov" (mir-mem-f "v_hp" off) sf)))
                            ((eq? vk 'f64)
                             (let ((fv (mir-eval-f64 ctx (cadr args) #f)))
                               (mir-emit-op! ctx "dmov" (mir-mem-d "v_hp" off) fv)))
                            (else
                             (let* ((rv (mir-eval-expr-reg ctx (cadr args)))
                                    (tu (mir-emit-unbox-int! ctx rv vk #f)))
                               (mir-emit-op! ctx "mov"
                                         (mir-mem-typed (mir-hv-ty sp) "v_hp" off)
                                         tu)))))))
                 ((targ-mir-homovec-alloc-end-spec h layout)
                  =>
                  (lambda (sp)
                    (mir-touch-hp-rw! ctx)
                    (let* ((n (targ-mir-unwrap-int (car args)))
                           (bytes (* n (expt 2 (mir-hv-shift sp))))
                           (words (quotient (+ bytes (- ws 1)) ws)))
                      (mir-emit-op! ctx "add"
                                "v_hp"
                                "v_hp"
                                (number->string (* (+ words sub-body) ws))))))
                 ((targ-mir-homovec-small-alloc-spec h layout)
                  =>
                  (lambda (sh)
                    (mir-touch-hp-rw! ctx)
                    (let* ((sp (car sh))
                           (has-fill? (cdr sh))
                           (esh (mir-hv-shift sp))
                           (vk (mir-hv-vkind sp))
                           (rsz (mir-eval-expr-reg ctx (car args)))
                           (rfill (and has-fill? (mir-eval-expr-reg ctx (cadr args))))
                           (tn (mir-fresh-t! ctx))
                           (tbytes (mir-fresh-t! ctx))
                           (th (mir-fresh-t! ctx))
                           (tw (mir-fresh-t! ctx))
                           (sa (mir-reg-i64! ctx "v_small_alloc"))
                           (sub-tag (+ (* (mir-hv-sub sp) (expt 2 htb))
                                       (mir-abi-hd-movable0 layout))))
                      (mir-emit-op! ctx "rsh" tn rsz (number->string tb-fx))
                      (if (= esh 0)
                          (mir-emit-op! ctx "mov" tbytes tn)
                          (mir-emit-op! ctx "lsh" tbytes tn (number->string esh)))
                      (mir-emit-op! ctx "lsh" th tbytes (number->string lf))
                      (if (not (= sub-tag 0))
                          (mir-emit-op! ctx "or" th th (number->string sub-tag)))
                      (mir-emit-op! ctx "mov" (mir-mem-i64 "v_hp" 0) th)
                      (if has-fill?
                          (let ((tj (mir-fresh-t! ctx))
                                (tp (mir-fresh-t! ctx))
                                (l-top (mir-fresh-lbl! ctx))
                                (l-done (mir-fresh-lbl! ctx))
                                (body-off (* sub-body ws)))
                            (cond ((eq? vk 'f32)
                                   (let ((fd (mir-fresh-ft! ctx))
                                         (sf (mir-fresh-f32t! ctx)))
                                     (mir-emit-op! ctx "dmov"
                                               fd
                                               (mir-mem-d rfill (- (* sub-body ws)
                                                                   (mir-abi-t-flonum layout))))
                                     (mir-emit-op! ctx "d2f" sf fd)
                                     (mir-emit-op! ctx "mov" tj "0")
                                     (mir-emit-lbl-def! ctx l-top)
                                     (mir-emit-op! ctx "bge" l-done tj tn)
                                     (mir-emit-op! ctx "lsh" tp tj (number->string esh))
                                     (mir-emit-op! ctx "add" tp "v_hp" tp)
                                     (mir-emit-op! ctx "fmov" (mir-mem-f tp body-off) sf)
                                     (mir-emit-op! ctx "add" tj tj "1")
                                     (mir-emit-op! ctx "jmp" l-top)
                                     (mir-emit-lbl-def! ctx l-done)))
                                  ((eq? vk 'f64)
                                   (let ((fd (mir-fresh-ft! ctx)))
                                     (mir-emit-op! ctx "dmov"
                                               fd
                                               (mir-mem-d rfill (- (* sub-body ws)
                                                                   (mir-abi-t-flonum layout))))
                                     (mir-emit-op! ctx "mov" tj "0")
                                     (mir-emit-lbl-def! ctx l-top)
                                     (mir-emit-op! ctx "bge" l-done tj tn)
                                     (mir-emit-op! ctx "lsh" tp tj (number->string esh))
                                     (mir-emit-op! ctx "add" tp "v_hp" tp)
                                     (mir-emit-op! ctx "dmov" (mir-mem-d tp body-off) fd)
                                     (mir-emit-op! ctx "add" tj tj "1")
                                     (mir-emit-op! ctx "jmp" l-top)
                                     (mir-emit-lbl-def! ctx l-done)))
                                  (else
                                   (let ((tu (mir-emit-unbox-int! ctx rfill vk #f)))
                                     (mir-emit-op! ctx "mov" tj "0")
                                     (mir-emit-lbl-def! ctx l-top)
                                     (mir-emit-op! ctx "bge" l-done tj tn)
                                     (if (= esh 0)
                                         (mir-emit-op! ctx "add" tp "v_hp" tj)
                                         (begin
                                           (mir-emit-op! ctx "lsh" tp tj (number->string esh))
                                           (mir-emit-op! ctx "add" tp "v_hp" tp)))
                                     (mir-emit-op! ctx "mov"
                                               (mir-mem-typed (mir-hv-ty sp) tp body-off)
                                               tu)
                                     (mir-emit-op! ctx "add" tj tj "1")
                                     (mir-emit-op! ctx "jmp" l-top)
                                     (mir-emit-lbl-def! ctx l-done))))))
                      (mir-emit-op! ctx "add"
                                sa
                                "v_hp"
                                (number->string
                                 (+ (* (- sub-body ref-body) ws)
                                    (mir-hv-tag sp))))
                      (mir-emit-op! ctx "add" tw tbytes (number->string (- ws 1)))
                      (mir-emit-op! ctx "and" tw tw (number->string (- ws)))
                      (mir-emit-op! ctx "add" tw tw (number->string (* sub-body ws)))
                      (mir-emit-op! ctx "add" "v_hp" "v_hp" tw))))
                 ((or (string=? h "MAKEVECTORSMALL1")
                      (string=? h "MAKEVECTORSMALL2"))
                  (mir-touch-hp-rw! ctx)
                  (let* ((rsz (mir-eval-expr-reg ctx (car args)))
                         (rfl (if (string=? h "MAKEVECTORSMALL2")
                                  (mir-eval-expr-opnd ctx (cadr args))
                                  "0"))
                         (tn (mir-fresh-t! ctx))
                         (th (mir-fresh-t! ctx))
                         (tj (mir-fresh-t! ctx))
                         (tp (mir-fresh-t! ctx))
                         (sa (mir-reg-i64! ctx "v_small_alloc"))
                         (l-top (mir-fresh-lbl! ctx))
                         (l-done (mir-fresh-lbl! ctx))
                         (sub-tag (+ (* (mir-abi-s-vector layout)
                                        (expt 2 htb))
                                     (mir-abi-hd-movable0 layout))))
                    (mir-emit-op! ctx "rsh" tn rsz (number->string tb-fx))
                    (mir-emit-op! ctx "lsh" th tn (number->string (+ lws lf)))
                    (if (not (= sub-tag 0))
                        (mir-emit-op! ctx "or" th th (number->string sub-tag)))
                    (mir-emit-op! ctx "mov" (mir-mem-i64 "v_hp" 0) th)
                    (mir-emit-op! ctx "mov" tj "0")
                    (mir-emit-lbl-def! ctx l-top)
                    (mir-emit-op! ctx "bge" l-done tj tn)
                    (mir-emit-op! ctx "lsh" tp tj (number->string lws))
                    (mir-emit-op! ctx "add" tp "v_hp" tp)
                    (mir-emit-op! ctx "mov" (mir-mem-i64 tp (* vec-body ws)) rfl)
                    (mir-emit-op! ctx "add" tj tj "1")
                    (mir-emit-op! ctx "jmp" l-top)
                    (mir-emit-lbl-def! ctx l-done)
                    (mir-emit-op! ctx "add"
                              sa
                              "v_hp"
                              (number->string
                               (+ (* (- vec-body ref-body) ws)
                                  (mir-abi-t-vector layout))))
                    (mir-emit-op! ctx "lsh" tp tn (number->string lws))
                    (mir-emit-op! ctx "add" tp tp (number->string (* vec-body ws)))
                    (mir-emit-op! ctx "add" "v_hp" "v_hp" tp)))
                 ((or (string=? h "SETCAR") (string=? h "SETCDR"))
                  (let* ((rp (mir-eval-expr-reg ctx (car args)))
                         (rv (mir-eval-expr-opnd ctx (cadr args)))
                         (f (if (string=? h "SETCAR") pair-car pair-cdr)))
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 rp (- (* (+ ref-body f) ws)
                                             (mir-abi-t-pair layout)))
                              rv)))
                 ((string=? h "SETBOX")
                  (let ((rb (mir-eval-expr-reg ctx (car args)))
                        (rv (mir-eval-expr-opnd ctx (cadr args))))
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 rb (- (* ref-body ws)
                                             (mir-abi-t-boxvalues layout)))
                              rv)))
                 ((string=? h "SET_CLO")
                  (let* ((rb (mir-eval-expr-reg ctx (car args)))
                         (idx (cadr args))
                         (rv (mir-eval-expr-opnd ctx (caddr args)))
                         (off (- (* (+ ref-body idx (- clo-fvars 1)) ws)
                                 (mir-abi-t-subtyped layout))))
                    (mir-emit-op! ctx "mov" (mir-mem-i64 rb off) rv)))
                 ((string=? h "CLOSURESET")
                  (let* ((rb (mir-eval-expr-reg ctx (car args)))
                         (rv (mir-eval-expr-opnd ctx (caddr args)))
                         (base-off (- (* (+ ref-body (- clo-fvars 1)) ws)
                                      (mir-abi-t-subtyped layout)))
                         (mem (mir-emit-fx-elem-mem-expr ctx "i64" rb (cadr args) lws base-off)))
                    (mir-emit-op! ctx "mov" mem rv)))
                 ((or (string=? h "VECTORSET") (string=? h "VALUESSET"))
                  (let* ((rv (mir-eval-expr-reg ctx (car args)))
                         (rval (mir-eval-expr-opnd ctx (caddr args)))
                         (tag (if (string=? h "VECTORSET")
                                  (mir-abi-t-vector layout)
                                  (mir-abi-t-boxvalues layout)))
                         (mem (mir-emit-fx-elem-mem-expr ctx "i64" rv (cadr args) lws
                                                         (- (* ref-body ws) tag))))
                    (mir-emit-op! ctx "mov" mem rval)))
                 ((string=? h "UNCHECKEDSTRUCTURESET")
                  (let* ((rs (mir-eval-expr-reg ctx (car args)))
                         (rval (mir-eval-expr-opnd ctx (cadr args)))
                         (tag (mir-abi-t-structure layout))
                         (mem (mir-emit-fx-elem-mem-expr ctx "i64" rs (caddr args) lws
                                                         (- (* ref-body ws) tag))))
                    (mir-emit-op! ctx "mov" mem rval)))
                 ((string=? h "VECTORSHRINK")
                  (let* ((rv (mir-eval-expr-reg ctx (car args)))
                         (ri (mir-eval-expr-reg ctx (cadr args)))
                         (th (mir-fresh-t! ctx))
                         (ti (mir-fresh-t! ctx))
                         (hoff (- (* (- ref-body 1) ws) (mir-abi-t-vector layout)))
                         (low-mask (- (expt 2 lf) 1)))
                    (mir-emit-op! ctx "mov" th (mir-mem-i64 rv hoff))
                    (mir-emit-op! ctx "and" th th (number->string low-mask))
                    (mir-emit-op! ctx "rsh" ti ri (number->string tb-fx))
                    (mir-emit-op! ctx "lsh" ti ti (number->string (+ lf lws)))
                    (mir-emit-op! ctx "add" th th ti)
                    (mir-emit-op! ctx "mov" (mir-mem-i64 rv hoff) th)))
                 ((targ-mir-homovec-shrink-spec h layout)
                  =>
                  (lambda (sp)
                    (let* ((rv (mir-eval-expr-reg ctx (car args)))
                           (ri (mir-eval-expr-reg ctx (cadr args)))
                           (th (mir-fresh-t! ctx))
                           (ti (mir-fresh-t! ctx))
                           (hoff (- (* (- ref-body 1) ws) (mir-hv-tag sp)))
                           (low-mask (- (expt 2 lf) 1)))
                      (mir-emit-op! ctx "mov" th (mir-mem-i64 rv hoff))
                      (mir-emit-op! ctx "and" th th (number->string low-mask))
                      (mir-emit-op! ctx "rsh" ti ri (number->string tb-fx))
                      (mir-emit-op! ctx "lsh" ti ti (number->string (+ lf (mir-hv-shift sp))))
                      (mir-emit-op! ctx "add" th th ti)
                      (mir-emit-op! ctx "mov" (mir-mem-i64 rv hoff) th))))
                 ((targ-mir-homovec-set-spec h layout)
                  =>
                  (lambda (sp-fix)
                    (let* ((sp (car sp-fix))
                           (fix-only? (cdr sp-fix))
                           (rv (mir-eval-expr-reg ctx (car args)))
                           (rval (mir-eval-expr-reg ctx (caddr args)))
                           (tu (mir-emit-unbox-int! ctx rval (mir-hv-vkind sp) fix-only?))
                           (off (- (* ref-body ws) (mir-hv-tag sp)))
                           (mem (mir-emit-fx-elem-mem-expr ctx (mir-hv-ty sp) rv (cadr args)
                                                           (mir-hv-shift sp) off)))
                      (mir-emit-op! ctx "mov" mem tu))))
                 ((targ-mir-homovec-floset-spec h layout)
                  =>
                  (lambda (sp)
                    (let* ((rv (mir-eval-expr-reg ctx (car args)))
                           (fv (mir-eval-f64 ctx (caddr args) #f))
                           (off (- (* ref-body ws) (mir-hv-tag sp)))
                           (ty (if (eq? (mir-hv-vkind sp) 'f32) "f" "d"))
                           (mem (mir-emit-fx-elem-mem-expr ctx ty rv (cadr args)
                                                           (mir-hv-shift sp) off)))
                      (if (eq? (mir-hv-vkind sp) 'f32)
                          (let ((sf (mir-fresh-f32t! ctx)))
                            (mir-emit-op! ctx "d2f" sf fv)
                            (mir-emit-op! ctx "fmov" mem sf))
                          (mir-emit-op! ctx "dmov" mem fv)))))
                 ((or (string=? h "BIGMSET") (string=? h "BIGFSET"))
                  (let* ((rres (mir-eval-expr-reg ctx (car args)))
                         (ri   (mir-eval-expr-reg ctx (cadr args)))
                         (rval (mir-eval-expr-reg ctx (caddr args)))
                         (m? (string=? h "BIGMSET"))
                         (fi (mir-emit-big-flip-idx! ctx ri (if m? 1 7)))
                         (tp (mir-emit-fx-elem-ptr! ctx rres fi (if m? 2 0)))
                         (tv (mir-fresh-t! ctx))
                         (off (- (* ref-body ws) (mir-abi-t-subtyped layout))))
                    (mir-emit-op! ctx "rsh" tv rval (number->string tb-fx))
                    (mir-emit-op! ctx "mov" (mir-mem-typed (if m? "u32" "u8") tp off) tv)))
                 ((string=? h "BIGACOPY")
                  (let* ((rres (mir-eval-expr-reg ctx (list-ref args 0)))
                         (ri   (mir-eval-expr-reg ctx (list-ref args 1)))
                         (ry   (mir-eval-expr-reg ctx (list-ref args 2)))
                         (rj   (mir-eval-expr-reg ctx (list-ref args 3)))
                         (tpres (mir-emit-fx-elem-ptr! ctx rres ri 3))
                         (tpy   (mir-emit-fx-elem-ptr! ctx ry rj 3))
                         (tv (mir-fresh-t! ctx))
                         (off (- (* ref-body ws) (mir-abi-t-subtyped layout))))
                    (mir-emit-op! ctx "mov" tv (mir-mem-i64 tpy off))
                    (mir-emit-op! ctx "mov" (mir-mem-i64 tpres off) tv)))
                 ((string=? h "BIGACAT")
                  (let* ((rx   (mir-eval-expr-reg ctx (list-ref args 0)))
                         (ri   (mir-eval-expr-reg ctx (list-ref args 1)))
                         (rhi  (mir-eval-expr-reg ctx (list-ref args 2)))
                         (rj   (mir-eval-expr-reg ctx (list-ref args 3)))
                         (rlo  (mir-eval-expr-reg ctx (list-ref args 4)))
                         (rk   (mir-eval-expr-reg ctx (list-ref args 5)))
                         (rdiv (mir-eval-expr-reg ctx (list-ref args 6)))
                         (tpx  (mir-emit-fx-elem-ptr! ctx rx ri 3))
                         (tphi (mir-emit-fx-elem-ptr! ctx rhi rj 3))
                         (tplo (mir-emit-fx-elem-ptr! ctx rlo rk 3))
                         (tdiv (mir-fresh-t! ctx))
                         (trsh (mir-fresh-t! ctx))
                         (vhi  (mir-fresh-t! ctx))
                         (vlo  (mir-fresh-t! ctx))
                         (off (- (* ref-body ws) (mir-abi-t-subtyped layout))))
                    (mir-emit-op! ctx "rsh" tdiv rdiv (number->string tb-fx))
                    (mir-emit-op! ctx "sub" trsh "64" tdiv)
                    (mir-emit-op! ctx "mov" vhi (mir-mem-i64 tphi off))
                    (mir-emit-op! ctx "mov" vlo (mir-mem-i64 tplo off))
                    (mir-emit-op! ctx "lsh" vhi vhi tdiv)
                    (mir-emit-op! ctx "ursh" vlo vlo trsh)
                    (mir-emit-op! ctx "or" vhi vhi vlo)
                    (mir-emit-op! ctx "mov" (mir-mem-i64 tpx off) vhi)))
                 ((string=? h "BIGANOT")
                  (let* ((rx (mir-eval-expr-reg ctx (car args)))
                         (ri (mir-eval-expr-reg ctx (cadr args)))
                         (tp (mir-emit-fx-elem-ptr! ctx rx ri 3))
                         (tv (mir-fresh-t! ctx))
                         (off (- (* ref-body ws) (mir-abi-t-subtyped layout))))
                    (mir-emit-op! ctx "mov" tv (mir-mem-i64 tp off))
                    (mir-emit-op! ctx "xor" tv tv "-1")
                    (mir-emit-op! ctx "mov" (mir-mem-i64 tp off) tv)))
                 ((targ-mir-biga-binop-kind h)
                  =>
                  (lambda (kind)
                    (let* ((rx (mir-eval-expr-reg ctx (list-ref args 0)))
                           (ri (mir-eval-expr-reg ctx (list-ref args 1)))
                           (ry (mir-eval-expr-reg ctx (list-ref args 2)))
                           (rj (mir-eval-expr-reg ctx (list-ref args 3)))
                           (tpx (mir-emit-fx-elem-ptr! ctx rx ri 3))
                           (tpy (mir-emit-fx-elem-ptr! ctx ry rj 3))
                           (ta (mir-fresh-t! ctx))
                           (tb (mir-fresh-t! ctx))
                           (off (- (* ref-body ws) (mir-abi-t-subtyped layout))))
                      (mir-emit-op! ctx "mov" ta (mir-mem-i64 tpx off))
                      (mir-emit-op! ctx "mov" tb (mir-mem-i64 tpy off))
                      (case kind
                        ((and)   (mir-emit-op! ctx "and" ta ta tb))
                        ((andc1) (mir-emit-op! ctx "xor" ta ta "-1") (mir-emit-op! ctx "and" ta ta tb))
                        ((andc2) (mir-emit-op! ctx "xor" tb tb "-1") (mir-emit-op! ctx "and" ta ta tb))
                        ((eqv)   (mir-emit-op! ctx "xor" ta ta tb)   (mir-emit-op! ctx "xor" ta ta "-1"))
                        ((ior)   (mir-emit-op! ctx "or"  ta ta tb))
                        ((nand)  (mir-emit-op! ctx "and" ta ta tb)   (mir-emit-op! ctx "xor" ta ta "-1"))
                        ((nor)   (mir-emit-op! ctx "or"  ta ta tb)   (mir-emit-op! ctx "xor" ta ta "-1"))
                        ((orc1)  (mir-emit-op! ctx "xor" ta ta "-1") (mir-emit-op! ctx "or"  ta ta tb))
                        ((orc2)  (mir-emit-op! ctx "xor" tb tb "-1") (mir-emit-op! ctx "or"  ta ta tb))
                        ((xor)   (mir-emit-op! ctx "xor" ta ta tb)))
                      (mir-emit-op! ctx "mov" (mir-mem-i64 tpx off) ta))))
                 ((string=? h "EXPR")
                  (mir-eval-expr-opnd ctx (car args)))
                 ((or (string=? h "BEGIN_SWITCH")
                      (string=? h "BEGIN_SWITCH_FIXNUM")
                      (string=? h "BEGIN_SWITCH_CHAR"))
                  (let ((rsw (mir-reg-i64! ctx "v_sw")))
                    (mir-eval-expr ctx (car args) rsw)
                    (set-car! sw-reg-box rsw)))
                 ((or (string=? h "SWITCH_CASE_GOTO")
                      (string=? h "SWITCH_FIXNUM_CASE_GOTO")
                      (string=? h "SWITCH_CHAR_CASE_GOTO"))
                  (mir-emit-op! ctx "beq"
                            (targ-mir-glbl-label lpfx (cadr args))
                            (car sw-reg-box)
                            (mir-imm-const-str layout (car args))))
                 ((string=? h "BEGIN_SWITCH_SYMKEY")
                  (let* ((rsw (mir-reg-i64! ctx "v_sw"))
                         (mod (cadr args))
                         (guard (caaddr args))
                         (l-end (mir-fresh-lbl! ctx))
                         (bkt-pfx (mir-fresh-lbl! ctx))
                         (t-sub (mir-abi-t-subtyped layout))
                         (th (mir-fresh-t! ctx)))
                    (mir-eval-expr ctx (car args) rsw)
                    (set-car! sw-reg-box (list rsw l-end bkt-pfx))
                    (cond ((string=? guard "SYMBOLP")
                           (mir-emit-mem-isa-branch! ctx t-sub (mir-abi-s-symbol layout) rsw #f l-end))
                          ((string=? guard "KEYWORDP")
                           (mir-emit-mem-isa-branch! ctx t-sub (mir-abi-s-keyword layout) rsw #f l-end))
                          (else
                           (let ((tt (mir-fresh-t! ctx))
                                 (thd (mir-fresh-t! ctx))
                                 (l-ok (mir-fresh-lbl! ctx)))
                             (mir-emit-op! ctx "and" tt rsw (number->string tmask))
                             (mir-emit-op! ctx "bne" l-end tt (number->string t-sub))
                             (mir-emit-op! ctx "mov"
                                       thd
                                       (mir-mem-i64 rsw (- (* (- ref-body 1) ws) t-sub)))
                             (mir-emit-op! ctx "and" thd thd (number->string smask))
                             (mir-emit-op! ctx "beq"
                                       l-ok
                                       thd
                                       (number->string (* (mir-abi-s-symbol layout) (expt 2 htb))))
                             (mir-emit-op! ctx "bne"
                                       l-end
                                       thd
                                       (number->string (* (mir-abi-s-keyword layout) (expt 2 htb))))
                             (mir-emit-lbl-def! ctx l-ok))))
                    (mir-emit-op! ctx "mov"
                              th
                              (mir-mem-i64 rsw (- (* (+ ref-body (mir-abi-symkey-hash-idx layout)) ws)
                                                  t-sub)))
                    (mir-emit-op! ctx "rsh" th th (number->string tb-fx))
                    (mir-emit-op! ctx "and" th th (number->string (- mod 1)))
                    (let loop ((j (- mod 1)) (lbls '()))
                      (if (>= j 0)
                          (loop (- j 1)
                                (cons (string-append bkt-pfx "_" (number->string j)) lbls))
                          (apply mir-emit-op! ctx "switch" th lbls)))))
                 ((string=? h "SWITCH_SYMKEY_CASE")
                  (let ((bkt-pfx (caddr (car sw-reg-box))))
                    (mir-emit-lbl-def! ctx
                                       (string-append bkt-pfx "_" (number->string (car args))))))
                 ((string=? h "SWITCH_SYMKEY_CASE_GOTO")
                  (let ((rsw (car (car sw-reg-box)))
                        (robj (mir-eval-expr-opnd ctx (car args))))
                    (mir-emit-op! ctx "beq"
                              (targ-mir-glbl-label lpfx (cadr args))
                              rsw
                              robj)))
                 ((string=? h "JUMPRET")
                  (let ((rd (mir-eval-expr-opnd ctx (car args))))
                    (mir-emit-cluster-jump-pc! ctx rd)))
                 ((or (string=? h "JUMPPRM")
                      (string=? h "JUMPPRMFIXED")
                      (string=? h "JUMPPRMFIXED_DIRECT")
                      (string=? h "JUMPEXTPRM"))
                  (mir-emit-nargs-arg! ctx (car args))
                  (let ((rd (mir-eval-expr-opnd ctx (cadr args))))
                    (mir-emit-jump-pc! ctx rd)))
                 ((or (string=? h "JUMPINT")
                      (string=? h "JUMPINTHOST")
                      (string=? h "JUMPINTFIXED"))
                  (let ((fixed-tgt
                         (and (string=? h "JUMPINTFIXED")
                              (= (length args) 4)
                              (pair? (list-ref args 3))
                              (eq? (car (list-ref args 3)) 'c-id-host)
                              (table-ref (mir-ctx-cluster-fixed-tbl ctx)
                                         (targ-mir-local-host-c-id
                                          (cdr (list-ref args 3)))
                                         #f))))
                    (if fixed-tgt
                        (mir-emit-op! ctx "jmp" fixed-tgt)
                        (let* ((dest-expr (cadr args))
                               (static-idx
                                (cond ((and (pair? dest-expr)
                                            (equal? (car dest-expr) "LBL")
                                            (pair? (cdr dest-expr)))
                                       (let ((n (targ-mir-unwrap-int (cadr dest-expr))))
                                         (and n (+ (mir-ctx-ph-lbl0 ctx) n))))
                                      ((and (pair? dest-expr)
                                            (eq? (car dest-expr) 'prc)
                                            (pair? (cdr dest-expr)))
                                       (targ-mir-unwrap-int (cadr dest-expr)))
                                      (else #f)))
                               (local-lbl
                                (and static-idx
                                     (table-ref (mir-ctx-cluster-lbl-tbl ctx)
                                                static-idx
                                                #f))))
                          (mir-emit-nargs-arg! ctx (car args))
                          (if local-lbl
                              (mir-emit-op! ctx "jmp" local-lbl)
                              (let ((rd (mir-eval-expr-opnd ctx dest-expr)))
                                (mir-emit-jump-pc! ctx rd)))))))
                 ((string=? h "JUMPGENNOTSAFE")
                  (mir-emit-nargs-arg! ctx (car args))
                  (let ((ts (mir-eval-expr-reg ctx (cadr args)))
                        (sr (mir-gvm-reg-var ctx self-reg)))
                    (mir-mark-reg-dirty! ctx self-reg)
                    (mir-emit-op! ctx "mov" sr ts)
                    (mir-emit-cluster-jump-pc! ctx
                     (mir-mem-i64 ts (- (* (+ ref-body lbl-entry) ws)
                                    (mir-abi-t-subtyped layout))))))
                 ((string=? h "JUMPGENSAFE")
                  (mir-emit-nargs-arg! ctx (car args))
                  (let ((ts (mir-eval-expr-reg ctx (cadr args)))
                        (sr (mir-gvm-reg-var ctx self-reg))
                        (l-bad (mir-fresh-lbl! ctx)))
                    (mir-mark-reg-dirty! ctx self-reg)
                    (mir-emit-op! ctx "mov" sr ts)
                    (mir-emit-mem-isa-branch! ctx (mir-abi-t-subtyped layout)
                                          (mir-abi-s-procedure layout)
                                          ts #f l-bad)
                    (mir-emit-cluster-jump-pc! ctx
                     (mir-mem-i64 ts (- (* (+ ref-body lbl-entry) ws)
                                    (mir-abi-t-subtyped layout))))
                    (mir-emit-lbl-def! ctx l-bad)
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "___ps" (mir-abi-ps-temp1 layout))
                              ts)
                    (mir-emit-jump-pc! ctx
                     (mir-mem-i64 "___ps" (mir-abi-ps-h-not-proc layout)))))
                 ((string=? h "JUMPGLONOTSAFE")
                  (mir-emit-nargs-arg! ctx (car args))
                  (let ((ga (mir-glo-addr-reg ctx (cdaddr args)))
                        (ts (mir-fresh-t! ctx))
                        (sr (mir-gvm-reg-var ctx self-reg)))
                    (mir-mark-reg-dirty! ctx self-reg)
                    (mir-emit-op! ctx "mov"
                              ts
                              (mir-mem-i64 ga (mir-abi-glo-val layout)))
                    (mir-emit-op! ctx "mov" sr ts)
                    (mir-emit-cluster-jump-pc! ctx
                     (mir-mem-i64 ts (- (* (+ ref-body lbl-entry) ws)
                                    (mir-abi-t-subtyped layout))))))
                 ((or (string=? h "JUMPGLOSAFE")
                      (string=? h "JUMPGLOFIXED"))
                  (mir-emit-nargs-arg! ctx (car args))
                  (let ((ga (mir-glo-addr-reg ctx (cdaddr args)))
                        (ts (mir-fresh-t! ctx))
                        (sr (mir-gvm-reg-var ctx self-reg))
                        (l-bad (mir-fresh-lbl! ctx)))
                    (mir-mark-reg-dirty! ctx self-reg)
                    (mir-emit-op! ctx "mov"
                              ts
                              (mir-mem-i64 ga (mir-abi-glo-val layout)))
                    (mir-emit-op! ctx "mov" sr ts)
                    (mir-emit-mem-isa-branch! ctx (mir-abi-t-subtyped layout)
                                          (mir-abi-s-procedure layout)
                                          ts #f l-bad)
                    (mir-emit-cluster-jump-pc! ctx
                     (mir-mem-i64 ts (- (* (+ ref-body lbl-entry) ws)
                                    (mir-abi-t-subtyped layout))))
                    (mir-emit-lbl-def! ctx l-bad)
                    (mir-emit-op! ctx "mov"
                              (mir-mem-i64 "___ps" (mir-abi-ps-temp4 layout))
                              ga)
                    (mir-emit-jump-pc! ctx
                     (mir-mem-i64 "___ps"
                              (mir-abi-ps-h-not-proc-glo layout)))))
                 (else
                  (compiler-internal-error
                   "targ-dump-mir-module, unexpected stmt" x)))
           (mir-reset-temps! ctx)))))
)

;; Pass-1 linear pre-analysis over a MIR host cluster:
;; - detects which procedures define a fixed-arity entry label
;; - builds cluster-fixed-tbl (local host C-id -> fixed MIR label)
;; - builds cluster-lbl-tbl (global ___lbltbl index -> MIR label) and [lo, hi]
;; - counts global-cell frequencies to hoist top <= 4 immutable ___G_* pointers
;; - computes union of GVM read/write resources and max clean-copy stack vars.
(define (mir-analyze-cluster cluster-objs nb-gvm-regs)
  (let ((glo-cnt (make-table 'test: equal?))
        (glo-keys '())
        (cluster-fixed-tbl (make-table 'test: equal?))
        (cluster-lbl-tbl (make-table))
        (lo-lbl #f)
        (hi-lbl #f)
        (union-rd-hp? #f)
        (union-wr-hp? #f)
        (union-rd-fp? #f)
        (union-wr-fp? #f)
        (union-rd-r (make-vector nb-gvm-regs #f))
        (union-wr-r (make-vector nb-gvm-regs #f))
        (max-wvars 0))
    (define (record-lbl! idx lbl-name)
      (table-set! cluster-lbl-tbl idx lbl-name)
      (if (or (not lo-lbl) (< idx lo-lbl)) (set! lo-lbl idx))
      (if (or (not hi-lbl) (> idx hi-lbl)) (set! hi-lbl idx)))
    (define (bump-glo! name-str)
      (let* ((gid (targ-mir-glo-c-id name-str))
             (old (table-ref glo-cnt gid 0)))
        (if (= old 0)
            (set! glo-keys (cons gid glo-keys)))
        (table-set! glo-cnt gid (+ old 1))))
    (for-each
     (lambda (obj)
       (let* ((proc (car obj))
              (p (cdr obj))
              (info (car p))
              (code (vector-ref info 0))
              (val-lbls (vector-ref info 1))
              (rd-res (vector-ref info 2))
              (wr-res (vector-ref info 3))
              (mw (vector-ref info 5))
              (code-len (vector-ref info 6))
              (uname (targ-unique-name proc))
              (local-host (targ-mir-local-host-c-id uname))
              (ph-lbl0 (targ-cell-val (caddr p)))
              (lpfx (string-append "L" (number->string ph-lbl0) "_"))
              (l-fixed (string-append lpfx "fixed"))
              (arity (targ-fixed-arity proc))
              (nb-val-lbls (length val-lbls))
              (has-fixed-glbl? #f))
         (if (stretchable-vector-ref rd-res 0) (set! union-rd-hp? #t))
         (if (stretchable-vector-ref wr-res 0) (set! union-wr-hp? #t))
         (if (stretchable-vector-ref rd-res 1) (set! union-rd-fp? #t))
         (if (stretchable-vector-ref wr-res 1) (set! union-wr-fp? #t))
         (if (> mw max-wvars) (set! max-wvars mw))
         (let loop-r ((k 0))
           (if (< k nb-gvm-regs)
               (begin
                 (if (stretchable-vector-ref rd-res (+ k 2))
                     (vector-set! union-rd-r k #t))
                 (if (stretchable-vector-ref wr-res (+ k 2))
                     (vector-set! union-wr-r k #t))
                 (loop-r (+ k 1)))))
         (letrec ((walk
                   (lambda (x)
                     (if (pair? x)
                         (cond ((eq? (car x) 'append)
                                (set! has-fixed-glbl? #t))
                               ((and (string? (car x)) (string=? (car x) "DEF_GLBL"))
                                (if (string=? (targ-mir-glbl-label lpfx (cadr x)) l-fixed)
                                    (set! has-fixed-glbl? #t)))
                               ((or (eq? (car x) 'c-id-glo)
                                    (eq? (car x) 'c-id-glo2)
                                    (eq? (car x) 'c-id-prm2))
                                (bump-glo! (cdr x)))
                               (else
                                (walk (car x))
                                (walk (cdr x))))))))
           (let loop ((i 0))
             (if (< i code-len)
                 (begin
                   (walk (stretchable-vector-ref code i))
                   (loop (+ i 1))))))
         (if (and arity has-fixed-glbl?)
             (begin
               (table-set! cluster-fixed-tbl local-host l-fixed)
               (record-lbl! (- ph-lbl0 1) l-fixed)))
         (let loop-v ((j 0))
           (if (< j nb-val-lbls)
               (begin
                 (record-lbl! (+ ph-lbl0 j)
                              (string-append lpfx "sw" (number->string j)))
                 (loop-v (+ j 1)))))))
     cluster-objs)
    (let ((cands '()))
      (for-each
       (lambda (gid)
         (let ((c (table-ref glo-cnt gid 0)))
           (if (>= c 2)
               (set! cands (cons (cons gid c) cands)))))
       glo-keys)
      (let ((glo-tbl (make-table 'test: equal?))
            (hoisted '()))
        (let pick ((k 0) (rem cands))
          (if (and (< k 4) (pair? rem))
              (let best-loop ((l (cdr rem)) (best (car rem)))
                (if (null? l)
                    (let ((vname (string-append "v_ga" (number->string k))))
                      (table-set! glo-tbl (car best) vname)
                      (set! hoisted (cons (cons vname (car best)) hoisted))
                      (pick (+ k 1)
                            (let del ((xs rem))
                              (cond ((null? xs) '())
                                    ((eq? (car xs) best) (cdr xs))
                                    (else (cons (car xs) (del (cdr xs))))))))
                    (best-loop (cdr l)
                               (if (> (cdar l) (cdr best)) (car l) best))))))
        (vector glo-tbl (reverse hoisted)
                cluster-fixed-tbl cluster-lbl-tbl
                (or lo-lbl 0) (or hi-lbl 0)
                union-rd-hp? union-wr-hp? union-rd-fp? union-wr-fp?
                union-rd-r union-wr-r max-wvars)))))

;; Identify basic blocks in a lowered MIR cluster body that have any incoming
;; edge other than the cluster entry switch (fallthrough from a non-terminator
;; or any intra-cluster branch/jump target).  Consecutive label definitions are
;; mapped to the same canonical BB representative so alias labels (e.g.
;; L<n>_m<k> / L<n>_sw<j> / L<n>_g<j>) share incoming-edge status accurately.
;; Splitting critical edges out of the cluster dispatch switch prevents
;; mir-gen -O2 make_conventional_ssa from hoisting all target PHI copies into
;; the switch predecessor block.
(define (mir-branch-op? op)
  (or (string=? op "jmp")
      (string=? op "bf")   (string=? op "bt")
      (string=? op "bo")   (string=? op "bno")
      (string=? op "ubo")  (string=? op "ubno")
      (string=? op "beq")  (string=? op "bne")
      (string=? op "blt")  (string=? op "ble")
      (string=? op "bgt")  (string=? op "bge")
      (string=? op "ubeq") (string=? op "ubne")
      (string=? op "ublt") (string=? op "uble")
      (string=? op "ubgt") (string=? op "ubge")
      (string=? op "dbeq") (string=? op "dbne")
      (string=? op "dblt") (string=? op "dble")
      (string=? op "dbgt") (string=? op "dbge")
      (string=? op "fbeq") (string=? op "fbne")
      (string=? op "fblt") (string=? op "fble")
      (string=? op "fbgt") (string=? op "fbge")))

(define (mir-compute-multi-in-bbs insns-fwd)
  (let ((lbl->bb (make-table 'test: equal?))
        (multi-in-bb (make-table 'test: equal?))
        (ref-lbls '())
        (prev-term? #t)
        (cur-bb #f))
    (for-each
     (lambda (item)
       (cond ((and (pair? item) (eq? (car item) 'lbl))
              (let ((lbl (cdr item)))
                (if (not cur-bb)
                    (begin
                      (set! cur-bb lbl)
                      (if (not prev-term?)
                          (table-set! multi-in-bb cur-bb #t))))
                (table-set! lbl->bb lbl cur-bb)))
             ((pair? item)
              (let ((op (car item)))
                (set! cur-bb #f)
                (if (and (mir-branch-op? op) (pair? (cdr item)))
                    (set! ref-lbls (cons (cadr item) ref-lbls)))
                (set! prev-term?
                      (or (string=? op "jmp")
                          (string=? op "ret")
                          (string=? op "switch")))))
             (else
              (set! cur-bb #f)
              (set! prev-term? #f))))
     insns-fwd)
    (for-each
     (lambda (r)
       (table-set! multi-in-bb (table-ref lbl->bb r r) #t))
     ref-lbls)
    (cons lbl->bb multi-in-bb)))

;; Scan MIR host clusters for external symbol imports and math prototypes.
;; When include-globals? is #f (self-contained dynamic .o1 mode), globals are
;; resolved through local D_glotbl instead of external ___G_* symbols.
;; Returns (vector imports-list need-f1? need-f2? need-fi? need-if?).
(define (mir-scan-clusters-imports mir-clusters include-globals? anchor-id)
  (let ((imports-tbl (make-table 'test: equal?))
        (imports-rev '())
        (need-proto-f1? #f)
        (need-proto-f2? #f)
        (need-proto-fi? #f)
        (need-proto-if? #f))
    (define (add-import! sym)
      (if (not (table-ref imports-tbl sym #f))
          (begin
            (table-set! imports-tbl sym #t)
            (set! imports-rev (cons sym imports-rev)))))
    (define (scan-imports-f64! e)
      (if (and (pair? e) (string? (car e)))
          (let* ((h (car e))
                 (c1 (targ-mir-f64-lib1-callee h))
                 (c2 (targ-mir-f64-lib2-callee h)))
            (if c1
                (begin
                  (set! need-proto-f1? #t)
                  (add-import! c1)))
            (if c2
                (begin
                  (set! need-proto-f2? #t)
                  (add-import! c2)))
            (for-each scan-imports-any! (cdr e)))))
    (define (scan-imports-any! x)
      (if (pair? x)
          (cond ((or (eq? (car x) 'c-id-glo)
                     (eq? (car x) 'c-id-glo2)
                     (eq? (car x) 'c-id-prm2))
                 (if include-globals?
                     (add-import! (targ-mir-glo-c-id (cdr x)))))
                ((and (string? (car x))
                      (or (string=? (car x) "F64INTEGERP")
                          (string=? (car x) "F64ODDP")
                          (string=? (car x) "F64EVENP")))
                 (set! need-proto-f1? #t)
                 (add-import! "floor")
                 (for-each scan-imports-any! (cdr x)))
                ((and (string? (car x))
                      (string=? (car x) "F64SCALBN"))
                 (set! need-proto-fi? #t)
                 (add-import! "scalbn")
                 (for-each scan-imports-any! (cdr x)))
                ((and (string? (car x))
                      (string=? (car x) "F64ILOGB"))
                 (set! need-proto-if? #t)
                 (add-import! "ilogb")
                 (for-each scan-imports-any! (cdr x)))
                ((and (string? (car x))
                      (or (targ-mir-f64-lib1-callee (car x))
                          (targ-mir-f64-lib2-callee (car x))))
                 (scan-imports-f64! x))
                (else
                 (scan-imports-any! (car x))
                 (scan-imports-any! (cdr x))))))
    (if (and anchor-id (pair? mir-clusters))
        (add-import! anchor-id))
    (for-each
     (lambda (cl)
       (for-each
        (lambda (obj)
          (let* ((info (cadr obj))
                 (code (vector-ref info 0))
                 (len (vector-ref info 6)))
            (let loop ((i 0))
              (if (< i len)
                  (begin
                    (scan-imports-any! (stretchable-vector-ref code i))
                    (loop (+ i 1)))))))
        (cdr cl)))
     mir-clusters)
    (vector (reverse imports-rev)
            need-proto-f1?
            need-proto-f2?
            need-proto-fi?
            need-proto-if?)))

;; Emit all bounded MIR host clusters onto port.
;; When glo-idx-tbl is #f (static mode), tables load via anchor-id and globals
;; reference external ___G_* symbols.  When glo-idx-tbl is a table (dynamic .o1
;; mode), tables reference local D_* module symbols and globals index D_glotbl.
(define (mir-emit-clusters! port mir-clusters layout anchor-id glo-idx-tbl)
  (let* ((ws (mir-abi-ws layout))
         (lbl-bytes (mir-abi-label-bytes layout))
         (self-reg (+ (targ-nb-arg-regs) 1))
         (nb-gvm-regs (targ-nb-gvm-regs))
         (lbl-shift
          (let loop ((k 0) (p 1))
            (cond ((= p lbl-bytes) k)
                  ((< p lbl-bytes) (loop (+ k 1) (* p 2)))
                  (else #f))))
         (cl-num 0))
    (for-each
     (lambda (cl)
       (let* ((fn-id (car cl))
              (cluster-objs (cdr cl))
              (cpfx (string-append "C" (number->string cl-num) "_"))
              (l-exit (string-append cpfx "exit"))
              (l-cdisp (string-append cpfx "cdisp"))
              (analysis (mir-analyze-cluster cluster-objs nb-gvm-regs))
              (glo-addr-tbl (vector-ref analysis 0))
              (hoisted-glos (vector-ref analysis 1))
              (cluster-fixed-tbl (vector-ref analysis 2))
              (cluster-lbl-tbl (vector-ref analysis 3))
              (lo-lbl (vector-ref analysis 4))
              (hi-lbl (vector-ref analysis 5))
              (union-rd-hp? (vector-ref analysis 6))
              (union-wr-hp? (vector-ref analysis 7))
              (union-rd-fp? (vector-ref analysis 8))
              (union-wr-fp? (vector-ref analysis 9))
              (union-rd-r (vector-ref analysis 10))
              (union-wr-r (vector-ref analysis 11))
              (max-wvars (vector-ref analysis 12))
              (span-lbls (+ (- hi-lbl lo-lbl) 1))
              (can-cdisp? (> span-lbls 1))
              (ctx (make-mir-ctx layout "" 0 "" l-exit self-reg
                                 glo-addr-tbl l-cdisp cluster-fixed-tbl
                                 cluster-lbl-tbl can-cdisp? nb-gvm-regs
                                 glo-idx-tbl)))
         (set! cl-num (+ cl-num 1))

         ;; Pre-register hoisted global address clean-copy registers.
         (for-each (lambda (p) (mir-reg-i64! ctx (car p))) hoisted-glos)
         (if (and glo-idx-tbl (pair? hoisted-glos))
             (mir-ctx-need-glo?-set! ctx #t))

         ;; Pre-register union of GVM resources across the cluster.
         (if (or union-rd-hp? union-wr-hp?) (mir-reg-i64! ctx "v_hp"))
         (if (or union-rd-fp? union-wr-fp?) (mir-reg-i64! ctx "v_fp"))
         (let loop-r ((k 0))
           (if (< k nb-gvm-regs)
               (begin
                 (if (or (vector-ref union-rd-r k)
                         (vector-ref union-wr-r k))
                     (mir-gvm-reg-var ctx k))
                 (loop-r (+ k 1)))))
         (let loop-w ((k 0))
           (if (< k max-wvars)
               (begin
                 (mir-reg-i64! ctx (string-append "v_w" (number->string k)))
                 (loop-w (+ k 1)))))

         ;; Lower every procedure in this cluster into the shared insn buffer.
         (for-each
          (lambda (obj)
            (let* ((proc (car obj))
                   (p (cdr obj))
                   (info (car p))
                   (code (vector-ref info 0))
                   (code-len (vector-ref info 6))
                   (ph-lbl0 (targ-cell-val (caddr p)))
                   (lpfx (string-append "L" (number->string ph-lbl0) "_"))
                   (l-fixed (string-append lpfx "fixed")))
              (mir-ctx-lpfx-set! ctx lpfx)
              (mir-ctx-ph-lbl0-set! ctx ph-lbl0)
              (mir-ctx-l-fixed-set! ctx l-fixed)
              (let ((if-stack (list '()))
                    (sw-reg-box (list #f))
                    (nargs-end-box (list #f)))
                (let loop ((i 0))
                  (if (< i code-len)
                      (begin
                        (mir-emit-stmt! ctx (stretchable-vector-ref code i)
                                    if-stack
                                    sw-reg-box
                                    nargs-end-box)
                        (loop (+ i 1))))))
              (mir-flush-list-alloc! ctx)
              (mir-reset-temps! ctx)))
          cluster-objs)

         (let* ((need-entry-disp? can-cdisp?)
                (use-sw-table? (> span-lbls 4)))
           (if need-entry-disp?
               (begin
                 (mir-ctx-need-lp?-set! ctx #t)
                 (mir-reg-i64! ctx "v_pc")
                 (mir-reg-i64! ctx "v_idx")))
           (let ((need-anc? (and (not glo-idx-tbl)
                                 (or (mir-ctx-need-lp? ctx)
                                     (mir-ctx-need-cns? ctx)
                                     (mir-ctx-need-sub? ctx)
                                     (mir-ctx-need-sym? ctx)
                                     (mir-ctx-need-key? ctx)))))
             (if need-anc?              (mir-reg-i64! ctx "v_anc"))
             (if (mir-ctx-need-lp? ctx) (mir-reg-i64! ctx "v_lp"))
             (if (mir-ctx-need-cns? ctx)(mir-reg-i64! ctx "v_cns"))
             (if (mir-ctx-need-sub? ctx)(mir-reg-i64! ctx "v_sub"))
             (if (mir-ctx-need-sym? ctx)(mir-reg-i64! ctx "v_sym"))
             (if (mir-ctx-need-key? ctx)(mir-reg-i64! ctx "v_key"))
             (if (mir-ctx-need-glo? ctx)(mir-reg-i64! ctx "v_glo"))

             ;; Write complete MIR function header, prologue, dispatch, body, and epilogue.
             (display fn-id port)
             (display ": func i64:___ps\n" port)

             ;; Emit chunked i64 local declarations.
             (let loop ((lst (reverse (mir-ctx-i64-locals-rev ctx))))
               (if (pair? lst)
                   (begin
                     (display "  local " port)
                     (let chunk ((k 0) (l lst))
                       (display "i64:" port)
                       (display (car l) port)
                       (if (and (pair? (cdr l)) (< k 7))
                           (begin
                             (display ", " port)
                             (chunk (+ k 1) (cdr l)))
                           (begin
                             (newline port)
                             (loop (cdr l))))))))

             ;; Emit chunked d (double) local declarations.
             (let loop ((lst (reverse (mir-ctx-f64-locals-rev ctx))))
               (if (pair? lst)
                   (begin
                     (display "  local " port)
                     (let chunk ((k 0) (l lst))
                       (display "d:" port)
                       (display (car l) port)
                       (if (and (pair? (cdr l)) (< k 7))
                           (begin
                             (display ", " port)
                             (chunk (+ k 1) (cdr l)))
                           (begin
                             (newline port)
                             (loop (cdr l))))))))

             ;; Emit chunked f (float32) local declarations.
             (let loop ((lst (reverse (mir-ctx-f32-locals-rev ctx))))
               (if (pair? lst)
                   (begin
                     (display "  local " port)
                     (let chunk ((k 0) (l lst))
                       (display "f:" port)
                       (display (car l) port)
                       (if (and (pair? (cdr l)) (< k 7))
                           (begin
                             (display ", " port)
                             (chunk (+ k 1) (cdr l)))
                           (begin
                             (newline port)
                             (loop (cdr l))))))))

             ;; Prologue: load only demanded module table pointers and hot GVM state.
             (if glo-idx-tbl
                 (begin
                   (if (mir-ctx-need-lp? ctx)
                       (begin
                         (display "  mov v_lp, D_lp\n" port)
                         (display "  mov v_lp, " port)
                         (display (mir-mem-i64 "v_lp" 0) port)
                         (newline port)))
                   (if (mir-ctx-need-cns? ctx)
                       (display "  mov v_cns, D_cnstbl\n" port))
                   (if (mir-ctx-need-sub? ctx)
                       (display "  mov v_sub, D_subtbl\n" port))
                   (if (mir-ctx-need-sym? ctx)
                       (display "  mov v_sym, D_symtbl\n" port))
                   (if (mir-ctx-need-key? ctx)
                       (display "  mov v_key, D_keytbl\n" port))
                   (if (mir-ctx-need-glo? ctx)
                       (display "  mov v_glo, D_glotbl\n" port))
                   (for-each
                    (lambda (p)
                      (let ((idx (table-ref glo-idx-tbl (cdr p) #f)))
                        (display "  mov " port)
                        (display (car p) port)
                        (display ", " port)
                        (display (mir-mem-i64 "v_glo" (* idx ws)) port)
                        (newline port)))
                    hoisted-glos))
                 (begin
                   (if need-anc?
                       (begin
                         (display "  mov v_anc, " port)
                         (display anchor-id port)
                         (newline port)))
                   (if (mir-ctx-need-lp? ctx)
                       (begin
                         (display "  mov v_lp, " port)
                         (display (mir-mem-i64 "v_anc" 0) port)
                         (newline port)
                         (display "  mov v_lp, " port)
                         (display (mir-mem-i64 "v_lp" 0) port)
                         (newline port)))
                   (if (mir-ctx-need-cns? ctx)
                       (begin
                         (display "  mov v_cns, " port)
                         (display (mir-mem-i64 "v_anc" ws) port)
                         (newline port)))
                   (if (mir-ctx-need-sub? ctx)
                       (begin
                         (display "  mov v_sub, " port)
                         (display (mir-mem-i64 "v_anc" (* 2 ws)) port)
                         (newline port)))
                   (if (mir-ctx-need-sym? ctx)
                       (begin
                         (display "  mov v_sym, " port)
                         (display (mir-mem-i64 "v_anc" (* 3 ws)) port)
                         (newline port)))
                   (if (mir-ctx-need-key? ctx)
                       (begin
                         (display "  mov v_key, " port)
                         (display (mir-mem-i64 "v_anc" (* 4 ws)) port)
                         (newline port)))
                   (for-each
                    (lambda (p)
                      (display "  mov " port)
                      (display (car p) port)
                      (display ", " port)
                      (display (cdr p) port)
                      (newline port))
                    hoisted-glos)))

             (if need-entry-disp?
                 (begin
                   (display "  mov v_pc, " port)
                   (display (mir-mem-i64 "___ps" (mir-abi-ps-pc layout)) port)
                   (newline port)))
             (if (table-ref (mir-ctx-i64-locals-tbl ctx) "v_hp" #f)
                 (begin
                   (display "  mov v_hp, " port)
                   (display (mir-mem-i64 "___ps" (mir-abi-ps-hp layout)) port)
                   (newline port)))
             (if (table-ref (mir-ctx-i64-locals-tbl ctx) "v_fp" #f)
                 (begin
                   (display "  mov v_fp, " port)
                   (display (mir-mem-i64 "___ps" (mir-abi-ps-fp layout)) port)
                   (newline port)))
             (let loop-ld ((k 0))
               (if (< k nb-gvm-regs)
                   (let ((rn (string-append "v_r" (number->string k))))
                     (if (table-ref (mir-ctx-i64-locals-tbl ctx) rn #f)
                         (begin
                           (display "  mov " port)
                           (display rn port)
                           (display ", " port)
                           (display (mir-mem-i64 "___ps"
                                             (+ (mir-abi-ps-r0 layout) (* k ws)))
                                    port)
                           (newline port)))
                     (loop-ld (+ k 1)))))

             ;; Unified entry + in-cluster indirect call/return dispatch hub.
             (let* ((insns-fwd (reverse (mir-ctx-insns-rev ctx)))
                    (ce-stubs-rev '()))
               (if need-entry-disp?
                   (let ((base-off (* lo-lbl lbl-bytes)))
                     (display l-cdisp port)
                     (display ":\n" port)
                     (display "  sub v_idx, v_pc, v_lp\n" port)
                     (if (not (= base-off 0))
                         (begin
                           (display "  sub v_idx, v_idx, " port)
                           (display (number->string base-off) port)
                           (newline port)))
                     (if (not use-sw-table?)
                         (begin
                           (let loop-b ((k 0))
                             (if (< k span-lbls)
                                 (let ((tgt (table-ref cluster-lbl-tbl (+ lo-lbl k) #f)))
                                   (if tgt
                                       (if (= k 0)
                                           (begin
                                             (display "  bf " port)
                                             (display tgt port)
                                             (display ", v_idx\n" port))
                                           (begin
                                             (display "  beq " port)
                                             (display tgt port)
                                             (display ", v_idx, " port)
                                             (display (number->string (* k lbl-bytes)) port)
                                             (newline port))))
                                   (loop-b (+ k 1)))))
                           (display "  jmp " port)
                           (display l-exit port)
                           (newline port))
                         (let* ((l-cdisp-in (string-append cpfx "cdisp_in"))
                                (bb-info (mir-compute-multi-in-bbs insns-fwd))
                                (lbl->bb (car bb-info))
                                (multi-in-bb (cdr bb-info))
                                (ce-idx 0))
                           (display "  ublt " port)
                           (display l-cdisp-in port)
                           (display ", v_idx, " port)
                           (display (number->string (* span-lbls lbl-bytes)) port)
                           (newline port)
                           (display "  jmp " port)
                           (display l-exit port)
                           (newline port)
                           (display l-cdisp-in port)
                           (display ":\n" port)
                           (if lbl-shift
                               (begin
                                 (display "  ursh v_idx, v_idx, " port)
                                 (display (number->string lbl-shift) port)
                                 (newline port))
                               (begin
                                 (display "  udiv v_idx, v_idx, " port)
                                 (display (number->string lbl-bytes) port)
                                 (newline port)))
                           (display "  switch v_idx" port)
                           (let loop-sw ((k 0))
                             (if (< k span-lbls)
                                 (let* ((raw (table-ref cluster-lbl-tbl (+ lo-lbl k) l-exit))
                                        (crit? (or (string=? raw l-exit)
                                                   (table-ref multi-in-bb
                                                              (table-ref lbl->bb raw raw)
                                                              #f)))
                                        (tgt (if crit?
                                                 (let ((sl (string-append cpfx "ce"
                                                                          (number->string ce-idx))))
                                                   (set! ce-idx (+ ce-idx 1))
                                                   (set! ce-stubs-rev
                                                         (cons (cons sl raw) ce-stubs-rev))
                                                   sl)
                                                 raw)))
                                   (display ", " port)
                                   (display tgt port)
                                   (loop-sw (+ k 1)))))
                           (newline port)))))

               ;; Lowered GVM body (streamed directly with zero string-append churn).
               (for-each
                (lambda (item) (mir-write-insn! port item))
                insns-fwd)

               ;; Critical-edge landing stubs (placed before l-exit so l-exit
               ;; remains the sole ret block and mir-gen clone_bbs stays off them).
               (for-each
                (lambda (st)
                  (display (car st) port)
                  (display ":\n  jmp " port)
                  (display (cdr st) port)
                  (newline port))
                (reverse ce-stubs-rev)))

             ;; Epilogue: write back only modified GVM state + v_pc to ___ps
             ;; and return to the trampoline / preserve_none bridge.
             (display l-exit port)
             (display ":\n" port)
             (if (table-ref (mir-ctx-i64-locals-tbl ctx) "v_pc" #f)
                 (begin
                   (display "  mov " port)
                   (display (mir-mem-i64 "___ps" (mir-abi-ps-pc layout)) port)
                   (display ", v_pc\n" port)))
             (if (or union-wr-hp? (mir-ctx-dirty-hp? ctx))
                 (begin
                   (display "  mov " port)
                   (display (mir-mem-i64 "___ps" (mir-abi-ps-hp layout)) port)
                   (display ", v_hp\n" port)))
             (if (or union-wr-fp? (mir-ctx-dirty-fp? ctx))
                 (begin
                   (display "  mov " port)
                   (display (mir-mem-i64 "___ps" (mir-abi-ps-fp layout)) port)
                   (display ", v_fp\n" port)))
             (let ((dirty-r (mir-ctx-dirty-regs-vec ctx)))
               (let loop-st ((k 0))
                 (if (< k nb-gvm-regs)
                     (let ((rn (string-append "v_r" (number->string k))))
                       (if (and (table-ref (mir-ctx-i64-locals-tbl ctx) rn #f)
                                (or (vector-ref union-wr-r k)
                                    (vector-ref dirty-r k)
                                    (= k self-reg)))
                           (begin
                             (display "  mov " port)
                             (display (mir-mem-i64 "___ps"
                                               (+ (mir-abi-ps-r0 layout) (* k ws)))
                                      port)
                             (display ", " port)
                             (display rn port)
                             (newline port)))
                       (loop-st (+ k 1))))))
             (display "  ret\n  endfunc\n" port)))))
     mir-clusters)))

;; Emit a single Direct-MIR module file (<base>.mir) for all MIR host clusters
;; and offloaded static scalar subtyped constants in the module.
(define (targ-dump-mir-module mir-filename linker-name mir-clusters mir-data-subs layout)
  (let* ((port (open-output-file-preserving-case mir-filename))
         (mod-id (targ-mir-module-id linker-name))
         (anchor-id (targ-mir-anchor-id linker-name))
         (scan (mir-scan-clusters-imports mir-clusters #t anchor-id))
         (imports (vector-ref scan 0))
         (need-proto-f1? (vector-ref scan 1))
         (need-proto-f2? (vector-ref scan 2))
         (need-proto-fi? (vector-ref scan 3))
         (need-proto-if? (vector-ref scan 4)))

    (display mod-id port)
    (display ": module\n" port)

    ;; Emit chunked import declarations.
    (let loop ((lst imports))
      (if (pair? lst)
          (begin
            (display "  import " port)
            (let chunk ((k 0) (l lst))
              (display (car l) port)
              (if (and (pair? (cdr l)) (< k 7))
                  (begin
                    (display ", " port)
                    (chunk (+ k 1) (cdr l)))
                  (begin
                    (newline port)
                    (loop (cdr l))))))))

    (if need-proto-f1?
        (display "  p_f64_1: proto d, d:x\n" port))
    (if need-proto-f2?
        (display "  p_f64_2: proto d, d:x, d:y\n" port))
    (if need-proto-fi?
        (display "  p_f64_i: proto d, d:x, i32:n\n" port))
    (if need-proto-if?
        (display "  p_i_f64: proto i32, d:x\n" port))

    ;; Emit chunked export declarations for MIR host clusters.
    (let loop ((lst mir-clusters))
      (if (pair? lst)
          (begin
            (display "  export " port)
            (let chunk ((k 0) (l lst))
              (display (caar l) port)
              (if (and (pair? (cdr l)) (< k 5))
                  (begin
                    (display ", " port)
                    (chunk (+ k 1) (cdr l)))
                  (begin
                    (newline port)
                    (loop (cdr l))))))))

    ;; Emit chunked export declarations for MIR-offloaded static data items.
    (if (pair? mir-data-subs)
        (mir-dump-sub-data-exports! port linker-name mir-data-subs))

    ;; Emit static scalar subtyped constants as native MIR u64 data blocks.
    (if (pair? mir-data-subs)
        (mir-dump-sub-data-items! port linker-name mir-data-subs layout))

    ;; Emit each bounded MIR host cluster.
    (mir-emit-clusters! port mir-clusters layout anchor-id #f)

    (display "endmodule\n" port)
    (close-output-port port)))

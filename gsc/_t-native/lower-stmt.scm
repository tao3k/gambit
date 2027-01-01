;;;============================================================================
;;; File: "_t-native/lower-stmt.scm"
;;; ARM64 lowering for Gambit targ-proc-code statements and procedures.
;;; Every value label (entry, fixed-entry, return/poll/GC continuation) gets
;;; its own direct machine-code address in ___lbltbl (ZERO switch dispatch!).
;;;============================================================================

(define (nlow-emit-set-nargs! c nargs-expr)
  (let ((u (nlow-unwrap nargs-expr)))
    (if (and (pair? u) (string? (car u)) (string=? (car u) "SET_NARGS"))
        (let ((n   (nlow-int-val (cadr u)))
              (t   (nctx-text c))
              (abi (nctx-abi c)))
          (a64-mov-imm64 t A64-X8 n)
          (a64-str-imm t A64-X8 A64-PS (nabi-ps-na abi))))))

(define (nlow-emit-jump-pc! c)
  ;; Tail-jump through ___LABEL_HOST_GET(___pc)
  (let ((t   (nctx-text c))
        (abi (nctx-abi c)))
    (a64-ldur t A64-X0 A64-PC (nabi-lbl-off-host abi))
    (a64-br t A64-X0)))

(define (nlow-emit-proc-check-jump! c not-proc-handler-off fail-setup-thunk)
  ;; Checks ___r4 is a procedure (tSUBTYPED + sPROCEDURE), loads pc = entry(r4),
  ;; and tail-jumps to ___LABEL_HOST_GET(pc); else runs fail-setup-thunk and
  ;; tail-jumps to ps->not-proc-handler.
  (let ((t    (nctx-text c))
        (abi  (nctx-abi c))
        (fail (gensym 'not_proc)))
    (a64-and-lowbits t A64-X8 A64-R4 (nabi-tb abi))
    (a64-cmp-imm t A64-X8 (nabi-t-subtyped abi))
    (a64-b-cond t A64-NE fail)
    (a64-ldur t A64-X8 A64-R4 (nabi-sub-off-header abi))
    (a64-lsr-imm t A64-X8 A64-X8 (nabi-htb abi))
    (a64-and-lowbits t A64-X8 A64-X8 (nabi-sb abi))
    (a64-cmp-imm t A64-X8 (nabi-s-procedure abi))
    (a64-b-cond t A64-NE fail)
    ;; Fast path: ___pc = ___LABEL_ENTRY_GET(___r4)
    (a64-ldur t A64-PC A64-R4 (nabi-lbl-off-entry abi))
    (nlow-emit-jump-pc! c)
    ;; Cold not-a-procedure handler
    (nbuf-label! t fail)
    (fail-setup-thunk)
    (a64-ldr-imm t A64-PC A64-PS not-proc-handler-off)
    (nlow-emit-jump-pc! c)))

(define (nlow-nothing-stmt? x)
  (let ((u (nlow-unwrap x)))
    (or (not u)
        (and (pair? u) (string? (car u)) (string=? (car u) "NOTHING")))))

;; Close active IF_NARGS_EQ chain (if any) by binding its shared done label.
(define (nlow-close-nargs-chain! c)
  (let ((done (vector-ref c 15)))
    (if done
        (begin
          (nbuf-label! (nctx-text c) done)
          (vector-set! c 15 #f)))))

;; Emit one statement from targ-proc-code into nobj-text.
(define (nlow-stmt! c stmt)
  (let ((t   (nctx-text c))
        (o   (nctx-obj c))
        (abi (nctx-abi c)))
    (if (or (not stmt) (char? stmt))
        #f
        (let ((h  (car stmt))
              (ws (nabi-ws abi)))
          (cond
            ((eq? h 'line) #f)

            ((eq? h 'cell)
             (nlow-stmt! c (targ-cell-val stmt)))

            ((memq h '(seq append))
             (for-each (lambda (s) (nlow-stmt! c s)) (cdr stmt)))

            ((eq? h 'label)
             (let* ((lbl (cdr stmt))
                    (n   (targ-cell-val (targ-lbl-num lbl))))
               (nbuf-label! t (nlow-get-glbl c n))
               (if (targ-lbl-val? lbl)
                   (let ((sym (table-ref (vector-ref c 14) n #f)))
                     (if sym
                         (begin
                           (nbuf-align! t 4)
                           (nobj-def-sym! o sym 'text (nbuf-len t) #f)
                           (nbuf-label! t (nlow-get-glbl c n))))))
               (if (and (not (vector-ref c 13))
                        (vector-ref c 11)
                        (not (targ-lbl-val? lbl))
                        (equal? n ""))
                   (begin
                     (nbuf-align! t 4)
                     (nobj-def-sym! o (vector-ref c 11) 'text (nbuf-len t) #f)
                     (if (vector-ref c 12)
                         (nobj-def-sym! o (vector-ref c 12) 'text (nbuf-len t) #t))
                     (nbuf-label! t (nlow-get-glbl c n))
                     (vector-set! c 13 #t)))))

            ((eq? h 'set-r)
             (nlow-val! c (caddr stmt) (nlow-gvm-reg (cadr stmt)) A64-X0))

            ((string? h)
             (let ((args (cdr stmt)))
               (cond
                 ((string=? h "NOTHING") #f)

                 ((string=? h "DEF_GLBL")
                  (let* ((glbl-arg (nlow-unwrap (car args)))
                         (k        (if (and (pair? glbl-arg) (eq? (car glbl-arg) 'glbl))
                                       (nlow-unwrap (cadr glbl-arg))
                                       glbl-arg)))
                    (nbuf-label! t (nlow-get-glbl c glbl-arg))
                    (if (and (not (vector-ref c 13))
                             (vector-ref c 11)
                             (equal? k ""))
                        (begin
                          (nbuf-align! t 4)
                          (nobj-def-sym! o (vector-ref c 11) 'text (nbuf-len t) #f)
                          (if (vector-ref c 12)
                              (nobj-def-sym! o (vector-ref c 12) 'text (nbuf-len t) #t))
                          (nbuf-label! t (nlow-get-glbl c glbl-arg))
                          (vector-set! c 13 #t)))))

                 ((string=? h "SET_NARGS")
                  (nlow-emit-set-nargs! c stmt))

                 ((string=? h "SET_R0") (nlow-val! c (car args) A64-R0 A64-X0))
                 ((string=? h "SET_R1") (nlow-val! c (car args) A64-R1 A64-X0))
                 ((string=? h "SET_R2") (nlow-val! c (car args) A64-R2 A64-X0))
                 ((string=? h "SET_R3") (nlow-val! c (car args) A64-R3 A64-X0))
                 ((string=? h "SET_R4") (nlow-val! c (car args) A64-R4 A64-X0))

                 ((string=? h "SET_STK")
                  (let ((off (* (- (nlow-int-val (car args))) ws)))
                    (nlow-val! c (cadr args) A64-X0 A64-X1)
                    (a64-str-off t A64-X0 A64-FP off A64-X1)))

                 ((string=? h "SET_STK_W")
                  (let* ((off  (* (- (nlow-int-val (car args))) ws))
                         (wreg (nlow-w-reg (car (cadr args)))))
                    (nlow-val! c (caddr args) wreg A64-X0)
                    (a64-str-off t wreg A64-FP off A64-X0)))

                 ((string=? h "SET_W")
                  (let ((wreg (nlow-w-reg (car (car args)))))
                    (nlow-val! c (cadr args) wreg A64-X0)))

                 ((string=? h "SET_F64")
                  (let ((dreg (nlow-f64-reg (car (car args)))))
                    (nlow-f64! c (cadr args) dreg 0 A64-X0)))

                 ((string=? h "SET_GLO")
                  (nlow-val! c (caddr args) A64-X9 A64-X0)
                  (a64-got-load t A64-X8 (native-glo-c-id (cdr (cadr args))))
                  (a64-add-imm t A64-X8 A64-X8 (nabi-glo-val abi))
                  (nlow-emit-set-glo! c A64-X8 A64-X9))

                 ;; Monotonic tmp-lo evaluation (x0, x1, x2) across all mutable stores
                 ;; guarantees nested expressions can never clobber earlier args.
                 ((string=? h "SET_CLO")
                  (let* ((idx (nlow-int-val (cadr args)))
                         (k   (+ idx (- (nabi-clo-freevars abi) 1)))
                         (off (nabi-sub-off-word abi k)))
                    (nlow-val! c (car args) A64-X0 A64-X1)
                    (nlow-val! c (caddr args) A64-X1 A64-X2)
                    (a64-mov t A64-X7 A64-X0)
                    (a64-mov t A64-X9 A64-X1)
                    (a64-add-offset t A64-X8 A64-X7 off A64-X10)
                    (nlow-emit-gc-store-slot! c A64-X7 A64-X8 A64-X9)))

                 ((string=? h "INIT_CLO")
                  ;; INIT_CLO(clo, entry_lbl): clo body word 0 = entry_lbl
                  (nlow-val! c (car args) A64-X0 A64-X1)
                  (nlow-val! c (cadr args) A64-X1 A64-X2)
                  (a64-stur t A64-X1 A64-X0 (nabi-sub-off-word abi 0)))

                 ((string=? h "ADJFP")
                  (let ((delta (* (- (nlow-int-val (car args))) ws)))
                    (a64-add-offset t A64-FP A64-FP delta A64-X8)))

                 ;; --- Mutable Heap Stores (Inline ___GENERATIONAL_GC=1 Write Barrier) ---
                 ((string=? h "SETCAR")
                  (nlow-val! c (car args) A64-X0 A64-X1)
                  (nlow-val! c (cadr args) A64-X1 A64-X2)
                  (a64-mov t A64-X7 A64-X0)
                  (a64-mov t A64-X9 A64-X1)
                  (a64-add-imm t A64-X8 A64-X7 (nabi-pair-off-car abi))
                  (nlow-emit-gc-store-slot! c A64-X7 A64-X8 A64-X9))

                 ((string=? h "SETCDR")
                  (nlow-val! c (car args) A64-X0 A64-X1)
                  (nlow-val! c (cadr args) A64-X1 A64-X2)
                  (a64-mov t A64-X7 A64-X0)
                  (a64-mov t A64-X9 A64-X1)
                  (a64-add-imm t A64-X8 A64-X7 (nabi-pair-off-cdr abi))
                  (nlow-emit-gc-store-slot! c A64-X7 A64-X8 A64-X9))

                 ((string=? h "SETCAR_INIT")
                  (nlow-val! c (car args) A64-X0 A64-X1)
                  (nlow-val! c (cadr args) A64-X1 A64-X2)
                  (a64-stur t A64-X1 A64-X0 (nabi-pair-off-car abi)))

                 ((string=? h "SETCDR_INIT")
                  (nlow-val! c (car args) A64-X0 A64-X1)
                  (nlow-val! c (cadr args) A64-X1 A64-X2)
                  (a64-stur t A64-X1 A64-X0 (nabi-pair-off-cdr abi)))

                 ((string=? h "VECTORSET")
                  (nlow-val! c (car args) A64-X0 A64-X1)
                  (nlow-val! c (cadr args) A64-X1 A64-X2)
                  (nlow-val! c (caddr args) A64-X2 A64-X3)
                  (nlow-fix-to-word-off! t abi A64-X1 A64-X1)
                  (a64-mov t A64-X7 A64-X0)
                  (a64-mov t A64-X9 A64-X2)
                  (a64-add-reg t A64-X8 A64-X7 A64-X1)
                  (a64-add-imm t A64-X8 A64-X8 (nabi-vec-off-body abi))
                  (nlow-emit-gc-store-slot! c A64-X7 A64-X8 A64-X9))

                 ((string=? h "VECTORSET_INIT")
                  (nlow-val! c (car args) A64-X0 A64-X1)
                  (nlow-val! c (cadr args) A64-X1 A64-X2)
                  (nlow-val! c (caddr args) A64-X2 A64-X3)
                  (nlow-fix-to-word-off! t abi A64-X1 A64-X1)
                  (a64-add-reg t A64-X0 A64-X0 A64-X1)
                  (a64-stur t A64-X2 A64-X0 (nabi-vec-off-body abi)))

                 ((string=? h "SETBOX")
                  (nlow-val! c (car args) A64-X0 A64-X1)
                  (nlow-val! c (cadr args) A64-X1 A64-X2)
                  (a64-mov t A64-X7 A64-X0)
                  (a64-mov t A64-X9 A64-X1)
                  (a64-add-imm t A64-X8 A64-X7 (nabi-sub-off-word abi 0))
                  (nlow-emit-gc-store-slot! c A64-X7 A64-X8 A64-X9))

                 ((string=? h "UNCHECKEDSTRUCTURESET")
                  ;; (obj, val, idx, type, proc)
                  (nlow-val! c (car args) A64-X0 A64-X1)
                  (nlow-val! c (cadr args) A64-X1 A64-X2)
                  (nlow-val! c (caddr args) A64-X2 A64-X3)
                  (nlow-fix-to-word-off! t abi A64-X2 A64-X2)
                  (a64-mov t A64-X7 A64-X0)
                  (a64-mov t A64-X9 A64-X1)
                  (a64-add-reg t A64-X8 A64-X7 A64-X2)
                  (a64-add-imm t A64-X8 A64-X8 (nabi-sub-off-word abi 0))
                  (nlow-emit-gc-store-slot! c A64-X7 A64-X8 A64-X9))

                 ;; --- Inline Vector / Structure Allocation ---
                 ((string=? h "BEGIN_ALLOC_VECTOR")
                  (let ((n (nlow-int-val (car args))))
                    (a64-mov-imm64 t A64-X8
                                   (nabi-make-hd abi (* n ws)
                                                 (nabi-s-vector abi) (nabi-movable0 abi)))
                    (a64-str-imm t A64-X8 A64-HP 0)))

                 ((string=? h "ADD_VECTOR_ELEM")
                  (let ((i (nlow-int-val (car args))))
                    (nlow-val! c (cadr args) A64-X0 A64-X1)
                    (a64-str-off t A64-X0 A64-HP
                                 (* (+ i (nabi-subtyped-body abi)) ws) A64-X1)))

                 ((string=? h "END_ALLOC_VECTOR")
                  (let ((n (nlow-int-val (car args))))
                    (a64-add-offset t A64-HP A64-HP
                                    (* (+ n (nabi-subtyped-body abi)) ws) A64-X8)))

                 ((string=? h "BEGIN_ALLOC_STRUCTURE")
                  (let ((n (nlow-int-val (car args))))
                    (a64-mov-imm64 t A64-X8
                                   (nabi-make-hd abi (* n ws)
                                                 (nabi-s-structure abi) (nabi-movable0 abi)))
                    (a64-str-imm t A64-X8 A64-HP 0)))

                 ((string=? h "ADD_STRUCTURE_ELEM")
                  (let ((i (nlow-int-val (car args))))
                    (nlow-val! c (cadr args) A64-X0 A64-X1)
                    (a64-str-off t A64-X0 A64-HP
                                 (* (+ i (nabi-subtyped-body abi)) ws) A64-X1)))

                 ((string=? h "END_ALLOC_STRUCTURE")
                  (let ((n (nlow-int-val (car args))))
                    (a64-add-offset t A64-HP A64-HP
                                    (* (+ n (nabi-subtyped-body abi)) ws) A64-X8)))

                 ((string=? h "MAKEVECTORSMALL2")
                  ;; MAKEVECTORSMALL2(n_fix, fill): allocates vector on hp, tagged ptr -> x19
                  (let ((lp   (gensym 'mvs_loop))
                        (done (gensym 'mvs_done)))
                    (nlow-val! c (car args) A64-X0 A64-X1)
                    (nlow-val! c (cadr args) A64-X1 A64-X2)
                    (nlow-fix-to-word-off! t abi A64-X0 A64-X0)
                    (a64-lsl-imm t A64-X2 A64-X0 (nabi-lf abi))
                    (let ((tagbits (+ (arithmetic-shift (nabi-s-vector abi) (nabi-htb abi))
                                      (nabi-movable0 abi))))
                      (if (not (= tagbits 0))
                          (begin
                            (a64-mov-imm64 t A64-X3 tagbits)
                            (a64-orr-reg t A64-X2 A64-X2 A64-X3))))
                    (a64-str-imm t A64-X2 A64-HP 0)
                    (a64-add-imm t A64-X19 A64-HP (nabi-t-vector abi))
                    (a64-add-imm t A64-HP A64-HP (nabi-subtyped-hdr-bytes abi))
                    (nbuf-label! t lp)
                    (a64-cbz t A64-X0 done)
                    (a64-str-imm t A64-X1 A64-HP 0)
                    (a64-add-imm t A64-HP A64-HP ws)
                    (a64-sub-imm t A64-X0 A64-X0 ws)
                    (a64-b t lp)
                    (nbuf-label! t done)))

                 ;; --- Control Flow & Entry Prologue ---
                 ((string=? h "IF_NARGS_EQ")
                  ;; Supports both fixed-arity (code == NOTHING) and multi-clause
                  ;; optional-argument dispatch chains cleanly!
                  (let* ((arity (nlow-int-val (car args)))
                         (body  (cadr args))
                         (done  (or (vector-ref c 15)
                                    (let ((l (gensym 'nargs_done)))
                                      (vector-set! c 15 l)
                                      l))))
                    (a64-ldr-imm t A64-X8 A64-PS (nabi-ps-na abi))
                    (if (nlow-nothing-stmt? body)
                        (if (= arity 0)
                            (a64-cbz t A64-X8 done)
                            (begin
                              (a64-cmp-imm t A64-X8 arity)
                              (a64-b-cond t A64-EQ done)))
                        (let ((next (gensym 'nargs_next)))
                          (if (= arity 0)
                              (a64-cbnz t A64-X8 next)
                              (begin
                                (a64-cmp-imm t A64-X8 arity)
                                (a64-b-cond t A64-NE next)))
                          (nlow-stmt! c body)
                          (a64-b t done)
                          (nbuf-label! t next)))))

                 ((string=? h "WRONG_NARGS")
                  (let ((lbl-n (nlow-int-val (car args))))
                    (nlow-load-mlbl! c A64-X8 (+ (nctx-lbl0 c) lbl-n) A64-X9)
                    (a64-str-imm t A64-X8 A64-PS (nabi-ps-temp1 abi))
                    (a64-ldr-imm t A64-PC A64-PS (nabi-ps-h-wrong-nargs abi))
                    (nlow-emit-jump-pc! c)
                    (nlow-close-nargs-chain! c)))

                 ((string=? h "IF")
                  (let ((skip (gensym 'if_end)))
                    (nlow-branch! c (car args) skip #f A64-X0)
                    (vector-set! c 8 (cons skip (vector-ref c 8)))))

                 ((string=? h "END_IF")
                  (let ((st (vector-ref c 8)))
                    (nbuf-label! t (car st))
                    (vector-set! c 8 (cdr st))))

                 ((string=? h "GOTO")
                  (a64-b t (nlow-get-glbl c (car args))))

                 ((string=? h "IF_GOTO")
                  (nlow-branch! c (car args) (nlow-get-glbl c (cadr args)) #t A64-X0))

                 ;; --- Safepoints: Stack/Interrupt Poll & Heap Limit Check ---
                 ((string=? h "POLL")
                  (let ((ret-n (nlow-int-val (car args)))
                        (ok    (gensym 'poll_ok)))
                    (a64-ldr-imm t A64-X8 A64-PS (nabi-ps-stack-trip abi))
                    (a64-cmp-reg t A64-FP A64-X8)
                    (a64-b-cond t A64-CS ok)
                    (nlow-load-mlbl! c A64-X8 (+ (nctx-lbl0 c) ret-n) A64-X9)
                    (a64-str-imm t A64-X8 A64-PS (nabi-ps-temp1 abi))
                    (a64-ldr-imm t A64-PC A64-PS (nabi-ps-h-stack abi))
                    (nlow-emit-jump-pc! c)
                    (nbuf-label! t ok)))

                 ((or (string=? h "CHECK_HEAP") (string=? h "CHECK_HEAP_FLO"))
                  (let ((ret-n (nlow-int-val (car args)))
                        (ok    (gensym 'heap_ok)))
                    (a64-ldr-imm t A64-X8 A64-PS (nabi-ps-heap-limit abi))
                    (a64-cmp-reg t A64-HP A64-X8)
                    (a64-b-cond t A64-LS ok)
                    (nlow-load-mlbl! c A64-X8 (+ (nctx-lbl0 c) ret-n) A64-X9)
                    (a64-str-imm t A64-X8 A64-PS (nabi-ps-temp1 abi))
                    (a64-ldr-imm t A64-PC A64-PS (nabi-ps-h-heap abi))
                    (nlow-emit-jump-pc! c)
                    (nbuf-label! t ok)))

                 ;; --- Tail Jumps & Calls ---
                 ((string=? h "JUMPRET")
                  (nlow-val! c (car args) A64-PC A64-X0)
                  (nlow-emit-jump-pc! c))

                 ((string=? h "JUMPINTFIXED")
                  (let* ((host-sym (cdr (cadddr args)))
                         (host-id  (native-mangle-c-id
                                     (if (pair? host-sym)
                                         (string-append (targ-cell-val (car host-sym))
                                                        (cdr host-sym))
                                         host-sym)))
                         (fixed-s  (table-ref (nctx-fixed-tbl c) host-id #f)))
                    (if fixed-s
                        (a64-b-sym t fixed-s)
                        (begin
                          (nlow-val! c (cadr args) A64-X8 A64-X0)
                          (a64-ldur t A64-X0 A64-X8 (nabi-lbl-off-host-label abi))
                          (a64-sub-imm t A64-PC A64-X8 (nabi-sizeof-lbl abi))
                          (a64-br t A64-X0)))))

                 ((or (string=? h "JUMPINTHOST") (string=? h "JUMPINT") (string=? h "JUMPPRM"))
                  (nlow-emit-set-nargs! c (car args))
                  (nlow-val! c (cadr args) A64-PC A64-X0)
                  (nlow-emit-jump-pc! c))

                 ((string=? h "JUMPPRMFIXED_DIRECT")
                  (let ((gfn (string-append "___GFM_" (native-mangle-c-id (cdr (caddr args))))))
                    (a64-b-sym t gfn)))

                 ((string=? h "JUMPPRMFIXED")
                  (nlow-val! c (cadr args) A64-X8 A64-X0)
                  (a64-ldur t A64-X0 A64-X8 (nabi-lbl-off-host-label abi))
                  (a64-sub-imm t A64-PC A64-X8 (nabi-sizeof-lbl abi))
                  (a64-br t A64-X0))

                 ((string=? h "JUMPGLOSAFE")
                  (let ((glo-sym (native-glo-c-id (cdr (caddr args)))))
                    (nlow-emit-set-nargs! c (car args))
                    (a64-got-load t A64-X9 glo-sym)
                    (a64-ldr-imm t A64-R4 A64-X9 (nabi-glo-val abi))
                    (nlow-emit-proc-check-jump!
                      c
                      (nabi-ps-h-not-proc-glo abi)
                      (lambda ()
                        (a64-got-load t A64-X9 glo-sym)
                        (a64-str-imm t A64-X9 A64-PS (nabi-ps-temp4 abi))))))

                 ((string=? h "JUMPGLONOTSAFE")
                  (let ((glo-sym (native-glo-c-id (cdr (caddr args)))))
                    (nlow-emit-set-nargs! c (car args))
                    (a64-got-load t A64-X9 glo-sym)
                    (a64-ldr-imm t A64-R4 A64-X9 (nabi-glo-val abi))
                    (a64-ldur t A64-PC A64-R4 (nabi-lbl-off-entry abi))
                    (nlow-emit-jump-pc! c)))

                 ((string=? h "JUMPGLOFIXED")
                  (let ((glo-sym (native-glo-c-id (cdr (caddr args)))))
                    (a64-got-load t A64-X9 glo-sym)
                    (a64-ldr-imm t A64-R4 A64-X9 (nabi-glo-val abi))
                    (a64-ldur t A64-X8 A64-R4 (nabi-lbl-off-entry abi))
                    (a64-ldur t A64-X0 A64-X8 (nabi-lbl-off-host-label abi))
                    (a64-sub-imm t A64-PC A64-X8 (nabi-sizeof-lbl abi))
                    (a64-br t A64-X0)))

                 ((string=? h "JUMPGENSAFE")
                  (nlow-emit-set-nargs! c (car args))
                  (nlow-val! c (cadr args) A64-R4 A64-X0)
                  (nlow-emit-proc-check-jump!
                    c
                    (nabi-ps-h-not-proc abi)
                    (lambda ()
                      (a64-str-imm t A64-R4 A64-PS (nabi-ps-temp1 abi)))))

                 ((or (string=? h "JUMPGENNOTSAFE") (string=? h "JUMPCLO"))
                  (nlow-emit-set-nargs! c (car args))
                  (nlow-val! c (cadr args) A64-R4 A64-X0)
                  (a64-ldur t A64-PC A64-R4 (nabi-lbl-off-entry abi))
                  (nlow-emit-jump-pc! c))

                 (else
                  (error "nlow-stmt!: unsupported stmt" stmt)))))

            (else
             (error "nlow-stmt!: unexpected stmt form" stmt)))))))

;; Lower one compiled Gambit procedure `obj` from prc-list into nobj-text.
(define (nlow-emit-proc! c obj proc-idx mod-name)
  (let* ((proc     (car obj))
         (p        (cdr obj))
         (info     (car p))
         (code     (vector-ref info 0))
         (val-lbls (vector-ref info 1))
         (lbl0     (targ-cell-val (caddr p)))
         (prefix   (string-append "___N_" (number->string proc-idx) "_"))
         (fixed-ok (targ-fixed-arity proc))
         (fixed-s  (and fixed-ok (string-append prefix "fixed")))
         (gfixed-s (and (targ-proc-direct-fixed-export? obj)
                        (native-gfixed-c-id mod-name (proc-obj-name proc))))
         (vlbl-tbl (make-table 'test: eqv?))
         (t        (nctx-text c))
         (o        (nctx-obj c)))
    (for-each
      (lambda (lbl)
        (let ((n (targ-cell-val (targ-lbl-num lbl))))
          (table-set! vlbl-tbl n (string-append prefix "L" (number->string n)))))
      val-lbls)

    (vector-set! c 6 lbl0)
    (vector-set! c 7 (make-table 'test: equal?))
    (vector-set! c 8 '())
    (vector-set! c 10 prefix)
    (vector-set! c 11 fixed-s)
    (vector-set! c 12 gfixed-s)
    (vector-set! c 13 #f)
    (vector-set! c 14 vlbl-tbl)
    (vector-set! c 15 #f)

    (nbuf-align! t 4)
    (stretchable-vector-for-each
      (lambda (stmt i)
        (if stmt (nlow-stmt! c stmt)))
      code)

    (if (and fixed-s (not (vector-ref c 13)))
        (begin
          (nbuf-align! t 4)
          (nobj-def-sym! o fixed-s 'text (nbuf-len t) #f)
          (if gfixed-s (nobj-def-sym! o gfixed-s 'text (nbuf-len t) #t))
          (a64-b-sym t (table-ref vlbl-tbl 0))))

    (cons vlbl-tbl fixed-s)))
